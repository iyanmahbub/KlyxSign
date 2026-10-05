//
//  IdentityParser.swift
//  KlyxSign/Services/Signing
//
//  First-party `.p12` PKCS#12 importer (`SecPKCS12Import`), X.509 certificate
//  metadata inspector, `.mobileprovision` CMS XML plist extractor, and SRP-6a
//  modular arithmetic helper on iOS 16.0+.
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

struct ParsedX509Metadata: Sendable, Equatable {
    var subjectCommonName: String
    var subjectOrganizationalUnit: String
    var subjectOrganization: String
    var issuerCommonName: String
    var issuerOrganizationalUnit: String
    var serialHex: String
    var notBefore: Date
    var notAfter: Date
    var issuerTLV: Data
    var subjectTLV: Data
    var serialTLV: Data
}

struct KlyxSigningIdentity: @unchecked Sendable {
    var certificateDER: Data
    var certificateChainDER: [Data]
    var privateKey: SecKey?
    var customSignBlock: (@Sendable (Data) throws -> Data)?
    var metadata: ParsedX509Metadata

    var teamID: String { metadata.subjectOrganizationalUnit }
    var commonName: String { metadata.subjectCommonName }

    var isECDSA: Bool {
        guard let privateKey,
              let attrs = SecKeyCopyAttributes(privateKey) as? [String: Any],
              let keyType = attrs[kSecAttrKeyType as String] as? String else {
            return false
        }
        return keyType == (kSecAttrKeyTypeECSECPrimeRandom as String)
    }

    func signCMSAttributes(_ explicitSetDER: Data) throws -> Data {
        if let customSignBlock {
            return try customSignBlock(explicitSetDER)
        }
        guard let privateKey else {
            throw KlyxSigningError.cmsSignatureFailed("Identity has no private key.")
        }
        let algorithm: SecKeyAlgorithm = isECDSA
            ? .ecdsaSignatureMessageX962SHA256
            : .rsaSignatureMessagePKCS1v15SHA256
        guard SecKeyIsAlgorithmSupported(privateKey, .sign, algorithm) else {
            throw KlyxSigningError.cmsSignatureFailed("Private key does not support SHA-256 signing.")
        }
        var unmanagedError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            algorithm,
            explicitSetDER as CFData,
            &unmanagedError
        ) as Data? else {
            let reason = unmanagedError?.takeRetainedValue().localizedDescription ?? "SecKeyCreateSignature failed"
            throw KlyxSigningError.cmsSignatureFailed(reason)
        }
        return signature
    }
}

struct ProvisioningProfileDocument: @unchecked Sendable {
    var rawData: Data
    var xmlData: Data
    var plist: [String: Any]
    var name: String
    var uuid: String
    var teamID: String
    var teamName: String
    var appIDName: String
    var creationDate: Date?
    var expirationDate: Date?
    var provisionedDevices: [String]
    var provisionsAllDevices: Bool
    var entitlements: [String: Any]
    var developerCertificates: [Data]
}

// MARK: - Identity & Provisioning Profile Parser

enum IdentityParser {

    static func importPKCS12(data: Data, password: String) throws -> KlyxSigningIdentity {
        guard !data.isEmpty else {
            throw KlyxSigningError.invalidCertificate("Empty .p12 file.")
        }
        let options: [String: Any] = [kSecImportExportPassphrase as String: password]
        var importedItems: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &importedItems)
        if status == errSecAuthFailed || status == errSecPkcs12VerifyFailure {
            throw KlyxSigningError.invalidPKCS12Password
        }
        guard status == errSecSuccess,
              let entries = importedItems as? [[String: Any]],
              let primary = entries.first else {
            throw KlyxSigningError.invalidCertificate("SecPKCS12Import failed (OSStatus \(status)).")
        }

        guard let identityObj = primary[kSecImportItemIdentity as String] else {
            throw KlyxSigningError.invalidCertificate("PKCS#12 archive contains no signing identity.")
        }
        let secIdentity = unsafeBitCast(identityObj as AnyObject, to: SecIdentity.self)

        var certRef: SecCertificate?
        guard SecIdentityCopyCertificate(secIdentity, &certRef) == errSecSuccess,
              let leafCert = certRef else {
            throw KlyxSigningError.invalidCertificate("Could not extract X.509 leaf certificate.")
        }

        var keyRef: SecKey?
        guard SecIdentityCopyPrivateKey(secIdentity, &keyRef) == errSecSuccess,
              let privateKey = keyRef else {
            throw KlyxSigningError.invalidCertificate("Could not extract private key.")
        }

        let leafDER = SecCertificateCopyData(leafCert) as Data
        var chainDERs: [Data] = []
        if let chainRefs = primary[kSecImportItemCertChain as String] as? [SecCertificate] {
            for cert in chainRefs {
                let der = SecCertificateCopyData(cert) as Data
                if der != leafDER && !chainDERs.contains(der) {
                    chainDERs.append(der)
                }
            }
        }

        let metadata = try X509CertificateInspector.parseMetadata(from: leafDER)
        return KlyxSigningIdentity(
            certificateDER: leafDER,
            certificateChainDER: chainDERs,
            privateKey: privateKey,
            customSignBlock: nil,
            metadata: metadata
        )
    }

    static func extractProfileXMLData(_ rawProfile: Data) -> Data? {
        guard !rawProfile.isEmpty else { return nil }
        let startTokens = [Data("<?xml".utf8), Data("<plist".utf8)]
        let endToken = Data("</plist>".utf8)
        for marker in startTokens {
            if let start = rawProfile.range(of: marker),
               let end = rawProfile.range(of: endToken, in: start.lowerBound..<rawProfile.endIndex) {
                return Data(rawProfile[start.lowerBound..<end.upperBound])
            }
        }
        if (try? PropertyListSerialization.propertyList(from: rawProfile, options: [], format: nil)) != nil {
            return rawProfile
        }
        return nil
    }

    static func profilePlist(_ rawProfile: Data) -> [String: Any]? {
        guard let xml = extractProfileXMLData(rawProfile),
              let parsed = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil),
              let dict = parsed as? [String: Any] else {
            return nil
        }
        return dict
    }

    static func profileCertificates(_ rawProfile: Data) -> [Data] {
        guard let dict = profilePlist(rawProfile),
              let certs = dict["DeveloperCertificates"] as? [Data] else {
            return []
        }
        return certs
    }

    static func certificateSHA1Fingerprint(_ certificateDER: Data) -> String {
        Data(Insecure.SHA1.hash(data: certificateDER))
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    static func profileCertificateMismatchMessage(leaf: Data, profileCertificates: [Data]) -> String {
        let selected = certificateSHA1Fingerprint(leaf)
        let profileFingerprints = profileCertificates
            .map(certificateSHA1Fingerprint)
            .sorted()
        let listed = profileFingerprints.isEmpty ? "none" : profileFingerprints.joined(separator: ", ")
        return "Provisioning profile certificate SHA-1 mismatch: selected .p12 leaf \(selected); profile certificate(s): \(listed). Select a matching .p12/profile pair."
    }

    static func profileDetails(_ rawProfile: Data) -> ProfileDetails? {
        guard let doc = try? parseMobileProvision(rawProfile) else {
            return nil
        }
        let appID = (doc.entitlements["application-identifier"] as? String) ?? doc.appIDName
        let getTaskAllow = (doc.entitlements["get-task-allow"] as? Bool) ?? false
        return ProfileDetails(
            name: doc.name,
            teamName: doc.teamName,
            teamID: doc.teamID,
            appID: appID,
            expiration: doc.expirationDate ?? .distantPast,
            creation: doc.creationDate,
            devices: doc.provisionedDevices,
            allDevices: doc.provisionsAllDevices,
            getTaskAllow: getTaskAllow,
            entitlementKeys: doc.entitlements.keys.sorted(),
            uuid: doc.uuid,
            localProvision: (doc.plist["LocalProvision"] as? Bool) ?? false
        )
    }

    static func parseMobileProvision(_ rawProfile: Data) throws -> ProvisioningProfileDocument {
        guard let xml = extractProfileXMLData(rawProfile),
              let parsed = try? PropertyListSerialization.propertyList(from: xml, options: [], format: nil),
              let dict = parsed as? [String: Any] else {
            throw KlyxSigningError.invalidProvisioningProfile("Could not locate embedded XML property list.")
        }

        let teamList = (dict["TeamIdentifier"] as? [String]) ?? []
        let entitlements = (dict["Entitlements"] as? [String: Any]) ?? [:]
        let fallbackTeam = (entitlements["com.apple.developer.team-identifier"] as? String) ?? ""
        let teamID = teamList.first ?? fallbackTeam

        return ProvisioningProfileDocument(
            rawData: rawProfile,
            xmlData: xml,
            plist: dict,
            name: (dict["Name"] as? String) ?? "Provisioning Profile",
            uuid: (dict["UUID"] as? String) ?? "",
            teamID: teamID,
            teamName: (dict["TeamName"] as? String) ?? teamID,
            appIDName: (dict["AppIDName"] as? String) ?? "",
            creationDate: dict["CreationDate"] as? Date,
            expirationDate: dict["ExpirationDate"] as? Date,
            provisionedDevices: (dict["ProvisionedDevices"] as? [String]) ?? [],
            provisionsAllDevices: (dict["ProvisionsAllDevices"] as? Bool) ?? false,
            entitlements: entitlements,
            developerCertificates: (dict["DeveloperCertificates"] as? [Data]) ?? []
        )
    }

    static func pbkdf2SHA256(password: Data, salt: Data, iterations: UInt32, keyByteCount: Int) -> Data {
        guard keyByteCount > 0 else { return Data() }
        var derived = [UInt8](repeating: 0, count: keyByteCount)
        password.withUnsafeBytes { pwRaw in
            salt.withUnsafeBytes { saltRaw in
                let pwPtr = pwRaw.bindMemory(to: Int8.self).baseAddress
                let saltPtr = saltRaw.bindMemory(to: UInt8.self).baseAddress
                _ = CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwPtr,
                    password.count,
                    saltPtr,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    iterations,
                    &derived,
                    keyByteCount
                )
            }
        }
        return Data(derived)
    }
}

// MARK: - X.509 DER Certificate Inspector

enum X509CertificateInspector {

    private struct ASN1Slice {
        var tag: UInt8
        var fullTLV: Data
        var body: Data
    }

    static func extractIssuerAndSerialTLV(from certDER: Data) throws -> (issuerTLV: Data, serialTLV: Data) {
        let meta = try parseMetadata(from: certDER)
        return (meta.issuerTLV, meta.serialTLV)
    }

    static func isIssuedBy(certificateDER: Data, candidateIssuerDER: Data) -> Bool {
        guard let certMeta = try? parseMetadata(from: certificateDER),
              let issuerMeta = try? parseMetadata(from: candidateIssuerDER) else {
            return false
        }
        return certMeta.issuerTLV == issuerMeta.subjectTLV
    }

    static func parseMetadata(from certDER: Data) throws -> ParsedX509Metadata {
        let outer = try readTLV(in: certDER, at: 0)
        guard outer.tag == 0x30 else {
            throw KlyxSigningError.invalidCertificate("Certificate is not an ASN.1 SEQUENCE.")
        }
        let tbs = try readTLV(in: outer.body, at: 0)
        guard tbs.tag == 0x30 else {
            throw KlyxSigningError.invalidCertificate("TBSCertificate is missing.")
        }

        var cursor = 0
        let first = try readTLVWithAdvance(in: tbs.body, cursor: &cursor)
        let serialSlice: ASN1Slice
        if first.tag == 0xA0 {
            serialSlice = try readTLVWithAdvance(in: tbs.body, cursor: &cursor)
        } else {
            serialSlice = first
        }
        guard serialSlice.tag == 0x02 else {
            throw KlyxSigningError.invalidCertificate("Missing X.509 serialNumber INTEGER.")
        }

        _ = try readTLVWithAdvance(in: tbs.body, cursor: &cursor) // signature AlgorithmIdentifier
        let issuerSlice = try readTLVWithAdvance(in: tbs.body, cursor: &cursor)
        let validitySlice = try readTLVWithAdvance(in: tbs.body, cursor: &cursor)
        let subjectSlice = try readTLVWithAdvance(in: tbs.body, cursor: &cursor)

        let issuerFields = parseDistinguishedName(issuerSlice.body)
        let subjectFields = parseDistinguishedName(subjectSlice.body)
        let (notBefore, notAfter) = parseValidity(validitySlice.body)
        let serialHex = serialSlice.body
            .drop { $0 == 0 && serialSlice.body.count > 1 }
            .map { String(format: "%02X", $0) }
            .joined()

        return ParsedX509Metadata(
            subjectCommonName: subjectFields.cn,
            subjectOrganizationalUnit: subjectFields.ou,
            subjectOrganization: subjectFields.org,
            issuerCommonName: issuerFields.cn,
            issuerOrganizationalUnit: issuerFields.ou,
            serialHex: serialHex,
            notBefore: notBefore,
            notAfter: notAfter,
            issuerTLV: issuerSlice.fullTLV,
            subjectTLV: subjectSlice.fullTLV,
            serialTLV: serialSlice.fullTLV
        )
    }

    private struct DistinguishedNameFields {
        var cn = ""
        var ou = ""
        var org = ""
    }

    private static func parseDistinguishedName(_ dnBody: Data) -> DistinguishedNameFields {
        var fields = DistinguishedNameFields()
        var cursor = 0
        while cursor < dnBody.count, let rdnSet = try? readTLVWithAdvance(in: dnBody, cursor: &cursor) {
            var setCursor = 0
            while setCursor < rdnSet.body.count,
                  let attrSeq = try? readTLVWithAdvance(in: rdnSet.body, cursor: &setCursor) {
                var attrCursor = 0
                guard let oidTLV = try? readTLVWithAdvance(in: attrSeq.body, cursor: &attrCursor),
                      oidTLV.tag == 0x06,
                      let valTLV = try? readTLVWithAdvance(in: attrSeq.body, cursor: &attrCursor) else {
                    continue
                }
                let text = decodeASN1String(valTLV)
                let oidBytes = Array(oidTLV.body)
                if oidBytes == KlyxASN1.oidCommonName {
                    fields.cn = text
                } else if oidBytes == KlyxASN1.oidOrgUnit {
                    fields.ou = text
                } else if oidBytes == KlyxASN1.oidOrgName {
                    fields.org = text
                }
            }
        }
        return fields
    }

    private static func decodeASN1String(_ slice: ASN1Slice) -> String {
        if slice.tag == 0x1E {
            // BMPString (big-endian UTF-16)
            return String(data: slice.body, encoding: .utf16BigEndian) ?? ""
        }
        return String(data: slice.body, encoding: .utf8)
            ?? String(data: slice.body, encoding: .isoLatin1)
            ?? ""
    }

    private static func parseValidity(_ body: Data) -> (Date, Date) {
        var cursor = 0
        let first = (try? readTLVWithAdvance(in: body, cursor: &cursor)).flatMap(parseASN1Date)
            ?? Date(timeIntervalSince1970: 0)
        let second = (try? readTLVWithAdvance(in: body, cursor: &cursor)).flatMap(parseASN1Date)
            ?? Date(timeIntervalSince1970: 0)
        return (first, second)
    }

    private static func parseASN1Date(_ slice: ASN1Slice) -> Date? {
        guard let raw = String(data: slice.body, encoding: .ascii) else { return nil }
        let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: "Z"))
        let digits = trimmed.prefix { $0.isNumber }
        var year = 0
        var idx = digits.startIndex

        func nextInt(_ length: Int) -> Int? {
            guard let end = digits.index(idx, offsetBy: length, limitedBy: digits.endIndex) else { return nil }
            let val = Int(digits[idx..<end])
            idx = end
            return val
        }

        if slice.tag == 0x17 {
            guard let twoDigit = nextInt(2) else { return nil }
            year = twoDigit >= 50 ? (1900 + twoDigit) : (2000 + twoDigit)
        } else if slice.tag == 0x18 {
            guard let fourDigit = nextInt(4) else { return nil }
            year = fourDigit
        } else {
            return nil
        }

        guard let month = nextInt(2),
              let day = nextInt(2),
              let hour = nextInt(2),
              let minute = nextInt(2) else {
            return nil
        }
        let second = nextInt(2) ?? 0
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    private static func readTLV(in data: Data, at offset: Int) throws -> ASN1Slice {
        var cursor = offset
        return try readTLVWithAdvance(in: data, cursor: &cursor)
    }

    private static func readTLVWithAdvance(in data: Data, cursor: inout Int) throws -> ASN1Slice {
        let base = data.startIndex
        guard cursor + 2 <= data.count else {
            throw KlyxSigningError.invalidCertificate("Truncated ASN.1 TLV.")
        }
        let start = cursor
        let tag = data[base + cursor]
        let lenByte = Int(data[base + cursor + 1])
        cursor += 2

        let bodyLen: Int
        if (lenByte & 0x80) == 0 {
            bodyLen = lenByte
        } else {
            let numOctets = lenByte & 0x7F
            guard numOctets > 0, numOctets <= 4, cursor + numOctets <= data.count else {
                throw KlyxSigningError.invalidCertificate("Invalid ASN.1 length.")
            }
            var acc = 0
            for idx in 0..<numOctets {
                acc = (acc << 8) | Int(data[base + cursor + idx])
            }
            cursor += numOctets
            bodyLen = acc
        }
        guard bodyLen >= 0, cursor + bodyLen <= data.count else {
            throw KlyxSigningError.invalidCertificate("ASN.1 value exceeds container bounds.")
        }
        let body = Data(data[(base + cursor)..<(base + cursor + bodyLen)])
        let full = Data(data[(base + start)..<(base + cursor + bodyLen)])
        cursor += bodyLen
        return ASN1Slice(tag: tag, fullTLV: full, body: body)
    }
}
