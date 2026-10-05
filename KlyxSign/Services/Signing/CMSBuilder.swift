//
//  CMSBuilder.swift
//  KlyxSign/Services/Signing
//
//  First-party ASN.1 DER encoder for Apple CoreEntitlements DER v1 blobs
//  (`CSMAGIC_EMBEDDED_DER_ENTITLEMENTS`), RFC 5652 detached CMS `SignedData`
//  (`CSMAGIC_BLOBWRAPPER`), PKCS#10 Certificate Signing Requests, and X.509v3
//  certificate structures on iOS 16.0+.
//

import CryptoKit
import Foundation
import Security

enum KlyxSigningError: LocalizedError, Equatable {
    case invalidMachO(String)
    case missingBundleInfoPlist(String)
    case missingExecutable(String)
    case invalidCertificate(String)
    case invalidPKCS12Password
    case invalidProvisioningProfile(String)
    case cmsSignatureFailed(String)
    case archiveFailed(String)
    case tweakInjectionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidMachO(let detail):
            return "Invalid Mach-O binary: \(detail)"
        case .missingBundleInfoPlist(let bundle):
            return "Missing or unreadable Info.plist in \(bundle)."
        case .missingExecutable(let name):
            return "Bundle executable '\(name)' does not exist."
        case .invalidCertificate(let detail):
            return "Invalid signing certificate: \(detail)"
        case .invalidPKCS12Password:
            return "Incorrect .p12 password or unsupported PKCS#12 MAC."
        case .invalidProvisioningProfile(let detail):
            return "Invalid provisioning profile: \(detail)"
        case .cmsSignatureFailed(let detail):
            return "Cryptographic signature failed: \(detail)"
        case .archiveFailed(let detail):
            return "Archive operation failed: \(detail)"
        case .tweakInjectionFailed(let detail):
            return "Tweak injection failed: \(detail)"
        }
    }
}

enum KlyxASN1 {
    static let oidSignedData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x02]
    static let oidData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
    static let oidSHA256: [UInt8] = [0x60, 0x86, 0x48, 0x01, 0x65, 0x03, 0x04, 0x02, 0x01]
    static let oidRSAEncryption: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
    static let oidSHA256WithRSA: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B]
    static let oidECDSAWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
    static let oidContentType: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x03]
    static let oidMessageDigest: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x04]
    static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03]
    static let oidOrgName: [UInt8] = [0x55, 0x04, 0x0A]
    static let oidOrgUnit: [UInt8] = [0x55, 0x04, 0x0B]

    static func tlv(tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        let len = content.count
        if len < 0x80 {
            out.append(UInt8(len))
        } else {
            var temp = len
            var lengthBytes: [UInt8] = []
            while temp > 0 {
                lengthBytes.insert(UInt8(temp & 0xFF), at: 0)
                temp >>= 8
            }
            out.append(0x80 | UInt8(lengthBytes.count))
            out.append(contentsOf: lengthBytes)
        }
        out.append(content)
        return out
    }

    static func sequence(_ items: [Data]) -> Data {
        tlv(tag: 0x30, Data(items.joined()))
    }

    static func setOfSorted(_ items: [Data]) -> Data {
        let sorted = items.sorted { lhs, rhs in
            lhs.lexicographicallyPrecedes(rhs)
        }
        return tlv(tag: 0x31, Data(sorted.joined()))
    }

    static func oid(_ bytes: [UInt8]) -> Data {
        tlv(tag: 0x06, Data(bytes))
    }

    static func null() -> Data {
        Data([0x05, 0x00])
    }

    static func boolean(_ value: Bool) -> Data {
        Data([0x01, 0x01, value ? 0xFF : 0x00])
    }

    static func integer(_ value: Int64) -> Data {
        if value == 0 {
            return Data([0x02, 0x01, 0x00])
        }
        var raw: [UInt8] = []
        var current = value
        while current != 0 && current != -1 {
            raw.insert(UInt8(truncatingIfNeeded: current), at: 0)
            current >>= 8
        }
        if value > 0, (raw.first ?? 0x80) >= 0x80 {
            raw.insert(0x00, at: 0)
        } else if value < 0, (raw.first ?? 0x00) < 0x80 {
            raw.insert(0xFF, at: 0)
        }
        return tlv(tag: 0x02, Data(raw))
    }

    static func positiveInteger(_ unsignedBytes: Data) -> Data {
        var trimmed = Array(unsignedBytes.drop { $0 == 0 })
        if trimmed.isEmpty {
            trimmed = [0x00]
        } else if (trimmed[0] & 0x80) != 0 {
            trimmed.insert(0x00, at: 0)
        }
        return tlv(tag: 0x02, Data(trimmed))
    }

    static func octetString(_ data: Data) -> Data {
        tlv(tag: 0x04, data)
    }

    static func bitString(_ data: Data, unusedBits: UInt8 = 0) -> Data {
        var body = Data([unusedBits])
        body.append(data)
        return tlv(tag: 0x03, body)
    }

    static func utf8String(_ text: String) -> Data {
        tlv(tag: 0x0C, Data(text.utf8))
    }

    static func asn1Time(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = comps.year ?? 2026
        let month = comps.month ?? 1
        let day = comps.day ?? 1
        let hour = comps.hour ?? 0
        let minute = comps.minute ?? 0
        let second = comps.second ?? 0
        if (1950...2049).contains(year) {
            let formatted = String(
                format: "%02d%02d%02d%02d%02d%02dZ",
                year % 100, month, day, hour, minute, second
            )
            return tlv(tag: 0x17, Data(formatted.utf8))
        }
        let formatted = String(
            format: "%04d%02d%02d%02d%02d%02dZ",
            year, month, day, hour, minute, second
        )
        return tlv(tag: 0x18, Data(formatted.utf8))
    }

    static func appendBE32(_ value: UInt32, to buffer: inout Data) {
        buffer.append(UInt8((value >> 24) & 0xFF))
        buffer.append(UInt8((value >> 16) & 0xFF))
        buffer.append(UInt8((value >> 8) & 0xFF))
        buffer.append(UInt8(value & 0xFF))
    }

    static func appendBE64(_ value: UInt64, to buffer: inout Data) {
        appendBE32(UInt32((value >> 32) & 0xFFFF_FFFF), to: &buffer)
        appendBE32(UInt32(value & 0xFFFF_FFFF), to: &buffer)
    }
}

// MARK: - CoreEntitlements DER v1 & RFC 5652 CMS SignedData Builder

enum CMSBuilder {

    static func normalizedEntitlements(_ entitlements: [String: Any]?) -> [String: Any]? {
        guard let entitlements, !entitlements.isEmpty else { return nil }
        return entitlements
    }

    static func encodeXMLEntitlementsBlob(_ entitlements: [String: Any]) throws -> Data? {
        guard !entitlements.isEmpty else { return nil }
        let xml = try PropertyListSerialization.data(
            fromPropertyList: entitlements,
            format: .xml,
            options: 0
        )
        return wrapCodeSignBlob(magic: 0xFADE_7171, payload: xml)
    }

    static func encodeDEREntitlementsBlob(_ entitlements: [String: Any]) -> Data? {
        guard !entitlements.isEmpty else { return nil }
        let rootDict = encodeEntitlementDictionary(entitlements)
        let app16 = KlyxASN1.tlv(tag: 0x70, KlyxASN1.integer(1) + rootDict)
        return wrapCodeSignBlob(magic: 0xFADE_7172, payload: app16)
    }

    static func emptyRequirementsBlob() -> Data {
        var out = Data()
        KlyxASN1.appendBE32(0xFADE_0C01, to: &out)
        KlyxASN1.appendBE32(12, to: &out)
        KlyxASN1.appendBE32(0, to: &out)
        return out
    }

    static func wrapCodeSignBlob(magic: UInt32, payload: Data) -> Data {
        var out = Data(capacity: 8 + payload.count)
        KlyxASN1.appendBE32(magic, to: &out)
        KlyxASN1.appendBE32(UInt32(8 + payload.count), to: &out)
        out.append(payload)
        return out
    }

    static func buildDetachedCMSBlobWrapper(
        codeDirectory: Data,
        leafCertificateDER: Data,
        certificateChainDER: [Data],
        isECDSA: Bool,
        signAttributes: (Data) throws -> Data
    ) throws -> Data {
        let (issuerTLV, serialTLV) = try X509CertificateInspector.extractIssuerAndSerialTLV(
            from: leafCertificateDER
        )
        let cdDigest = Data(SHA256.hash(data: codeDirectory))

        let attributes: [Data] = [
            makeAttribute(oid: KlyxASN1.oidContentType, value: KlyxASN1.oid(KlyxASN1.oidData)),
            makeAttribute(oid: KlyxASN1.oidMessageDigest, value: KlyxASN1.octetString(cdDigest))
        ]

        let sortedAttributes = attributes.sorted { $0.lexicographicallyPrecedes($1) }
        let joinedAttrs = Data(sortedAttributes.joined())

        // RFC 5652 §5.4: digest & sign over EXPLICIT SET (0x31), transmit IMPLICIT [0] (0xA0).
        let explicitSetForSigning = KlyxASN1.tlv(tag: 0x31, joinedAttrs)
        let implicitSignedAttrs = KlyxASN1.tlv(tag: 0xA0, joinedAttrs)
        let signatureBytes = try signAttributes(explicitSetForSigning)

        let sha256AlgID = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidSHA256), KlyxASN1.null()])
        let sigAlgID: Data
        if isECDSA {
            sigAlgID = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidECDSAWithSHA256)])
        } else {
            sigAlgID = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidRSAEncryption), KlyxASN1.null()])
        }

        let issuerAndSerial = KlyxASN1.sequence([issuerTLV, serialTLV])
        let signerInfo = KlyxASN1.sequence([
            KlyxASN1.integer(1),
            issuerAndSerial,
            sha256AlgID,
            implicitSignedAttrs,
            sigAlgID,
            KlyxASN1.octetString(signatureBytes)
        ])

        var certSetBytes = Data()
        certSetBytes.append(leafCertificateDER)
        for extraCert in certificateChainDER where extraCert != leafCertificateDER && !extraCert.isEmpty {
            certSetBytes.append(extraCert)
        }
        let certificatesImplicit = KlyxASN1.tlv(tag: 0xA0, certSetBytes)
        let encapContentInfo = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidData)])

        let signedData = KlyxASN1.sequence([
            KlyxASN1.integer(1),
            KlyxASN1.setOfSorted([sha256AlgID]),
            encapContentInfo,
            certificatesImplicit,
            KlyxASN1.setOfSorted([signerInfo])
        ])

        let contentInfo = KlyxASN1.sequence([
            KlyxASN1.oid(KlyxASN1.oidSignedData),
            KlyxASN1.tlv(tag: 0xA0, signedData)
        ])
        return wrapCodeSignBlob(magic: 0xFADE_0B01, payload: contentInfo)
    }

    // MARK: - PKCS#10 CSR & X.509 Builders

    static func buildCSRInfo(rsaPublicKeyPKCS1: Data, commonName: String) -> Data {
        let dnAttr = KlyxASN1.sequence([
            KlyxASN1.oid(KlyxASN1.oidCommonName),
            KlyxASN1.utf8String(commonName.isEmpty ? "KlyxSign" : commonName)
        ])
        let subject = KlyxASN1.sequence([KlyxASN1.setOfSorted([dnAttr])])
        let rsaAlg = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidRSAEncryption), KlyxASN1.null()])
        let spki = KlyxASN1.sequence([rsaAlg, KlyxASN1.bitString(rsaPublicKeyPKCS1)])
        let emptyAttributes = KlyxASN1.tlv(tag: 0xA0, Data())
        return KlyxASN1.sequence([KlyxASN1.integer(0), subject, spki, emptyAttributes])
    }

    static func finishCSR(tbsCSRInfo: Data, rsaSHA256Signature: Data) -> Data {
        let sigAlg = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidSHA256WithRSA), KlyxASN1.null()])
        return KlyxASN1.sequence([tbsCSRInfo, sigAlg, KlyxASN1.bitString(rsaSHA256Signature)])
    }

    // swiftlint:disable:next function_parameter_count
    static func buildX509TBSCertificate(
        serialNumber: UInt64,
        issuerCN: String,
        subjectCN: String,
        organization: String?,
        notBefore: Date,
        notAfter: Date,
        subjectRSAPublicKeyPKCS1: Data,
        isCA: Bool
    ) -> Data {
        let versionExplicit = KlyxASN1.tlv(tag: 0xA0, KlyxASN1.integer(2))
        var serialRaw = Data()
        KlyxASN1.appendBE64(serialNumber == 0 ? 1 : serialNumber, to: &serialRaw)
        let serialTLV = KlyxASN1.positiveInteger(serialRaw)
        let sigAlg = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidSHA256WithRSA), KlyxASN1.null()])
        let issuer = makeDistinguishedName(commonName: issuerCN, organization: organization)
        let validity = KlyxASN1.sequence([KlyxASN1.asn1Time(notBefore), KlyxASN1.asn1Time(notAfter)])
        let subject = makeDistinguishedName(commonName: subjectCN, organization: organization)
        let rsaAlg = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidRSAEncryption), KlyxASN1.null()])
        let spki = KlyxASN1.sequence([rsaAlg, KlyxASN1.bitString(subjectRSAPublicKeyPKCS1)])

        let basicConstraintsOID: [UInt8] = [0x55, 0x1D, 0x13]
        let bcValue = KlyxASN1.sequence(isCA ? [KlyxASN1.boolean(true)] : [])
        let bcExt = KlyxASN1.sequence([
            KlyxASN1.oid(basicConstraintsOID),
            KlyxASN1.boolean(true),
            KlyxASN1.octetString(bcValue)
        ])
        let exts = KlyxASN1.tlv(tag: 0xA3, KlyxASN1.sequence([bcExt]))

        return KlyxASN1.sequence([
            versionExplicit, serialTLV, sigAlg, issuer, validity, subject, spki, exts
        ])
    }

    static func finishX509Certificate(tbsCertificate: Data, rsaSHA256Signature: Data) -> Data {
        let sigAlg = KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidSHA256WithRSA), KlyxASN1.null()])
        return KlyxASN1.sequence([tbsCertificate, sigAlg, KlyxASN1.bitString(rsaSHA256Signature)])
    }

    // MARK: - Private Helpers

    private static func makeAttribute(oid: [UInt8], value: Data) -> Data {
        KlyxASN1.sequence([
            KlyxASN1.oid(oid),
            KlyxASN1.setOfSorted([value])
        ])
    }

    private static func makeDistinguishedName(commonName: String, organization: String?) -> Data {
        var rdns: [Data] = [
            KlyxASN1.setOfSorted([
                KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidCommonName), KlyxASN1.utf8String(commonName)])
            ])
        ]
        if let organization, !organization.isEmpty {
            rdns.append(
                KlyxASN1.setOfSorted([
                    KlyxASN1.sequence([KlyxASN1.oid(KlyxASN1.oidOrgName), KlyxASN1.utf8String(organization)])
                ])
            )
        }
        return KlyxASN1.sequence(rdns)
    }

    private static func encodeEntitlementDictionary(_ dict: [String: Any]) -> Data {
        var pairs: [Data] = []
        let sortedKeys = dict.keys.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        for key in sortedKeys {
            guard let rawVal = dict[key], let encodedVal = encodeEntitlementValue(rawVal) else {
                continue
            }
            pairs.append(KlyxASN1.sequence([KlyxASN1.utf8String(key), encodedVal]))
        }
        return KlyxASN1.tlv(tag: 0x31, Data(pairs.joined()))
    }

    private static func encodeEntitlementValue(_ value: Any) -> Data? {
        // swiftlint:disable:next legacy_objc_type
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return KlyxASN1.boolean(number.boolValue)
            }
            return KlyxASN1.integer(number.int64Value)
        }
        if let text = value as? String {
            return KlyxASN1.utf8String(text)
        }
        if let bytes = value as? Data {
            return KlyxASN1.octetString(bytes)
        }
        if let list = value as? [Any] {
            let children = list.compactMap { encodeEntitlementValue($0) }
            return KlyxASN1.sequence(children)
        }
        if let subDict = value as? [String: Any] {
            return encodeEntitlementDictionary(subDict)
        }
        return nil
    }
}
