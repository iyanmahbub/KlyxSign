//
//  OCSPDERCodec.swift
//  KlyxSign/Services
//
//  Pure X.509 AIA inspection and RFC 6960 ASN.1 DER OCSP request/response codec.
//  Never retains, logs, or serializes private key material.
//

import CryptoKit
import Foundation
import KlyxShared
import Security

struct OCSPCertID: Equatable, Hashable, Sendable {
    let issuerNameHash: Data
    let issuerKeyHash: Data
    let serialBytes: Data
    let serialTLV: Data
}

struct ParsedX509Certificate: Equatable, Sendable {
    let serialBytes: Data
    let serialTLV: Data
    let issuerTLV: Data
    let subjectTLV: Data
    let spkiKeyBytes: Data
    let notBefore: Date
    let notAfter: Date
    let ocspResponderURL: URL?
}

struct BuiltOCSPRequest: Equatable, Sendable {
    let derBytes: Data
    let responderURL: URL
    let certID: OCSPCertID
}

struct OCSPP12Material: Equatable, Sendable {
    let leafDER: Data
    let chainDERs: [Data]
}

enum OCSPCodecError: LocalizedError, Equatable {
    case invalidCertificateDER
    case wrongP12Password
    case unreadableP12
    case missingIssuerCertificate
    case missingResponderURL
    case issuerMismatch

    var errorDescription: String? {
        switch self {
        case .invalidCertificateDER:
            return "Certificate X.509 DER structure is invalid."
        case .wrongP12Password:
            return "Stored .p12 password was rejected."
        case .unreadableP12:
            return "Could not decode certificates from .p12 archive."
        case .missingIssuerCertificate:
            return "Issuer CA certificate could not be resolved for OCSP verification."
        case .missingResponderURL:
            return "Certificate does not declare an Authority Information Access OCSP URL."
        case .issuerMismatch:
            return "Issuer certificate Subject DN does not match leaf Issuer DN."
        }
    }
}

enum OCSPDERCodec {

    static let sha1OIDBytes = Data([0x2B, 0x0E, 0x03, 0x02, 0x1A])
    static let aiaExtensionOID = Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x01, 0x01])
    static let ocspAccessMethodOID = Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x30, 0x01])
    static let basicOCSPResponseOID = Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x30, 0x01, 0x01])
    static let appleFallbackOCSPURL = "http://ocsp.apple.com/ocsp03-wwdrg3"

    // MARK: - Public Certificate Extraction (Private-Key Safe)

    /// Extracts ONLY public X.509 leaf and intermediate DER certificates from a `.p12` blob.
    /// Private keys are never copied out or retained.
    nonisolated static func extractCertificatesFromP12(data: Data, password: String) throws -> OCSPP12Material {
        var importedItems: CFArray?
        let options = [kSecImportExportPassphrase as String: password] as CFDictionary
        let status = SecPKCS12Import(data as CFData, options, &importedItems)
        if status == errSecAuthFailed {
            throw OCSPCodecError.wrongP12Password
        }
        if status == errSecSuccess,
           let records = importedItems as? [[String: Any]],
           let first = records.first,
           let rawIdentity = first[kSecImportItemIdentity as String] {
            let secIdentity = unsafeBitCast(rawIdentity as AnyObject, to: SecIdentity.self)
            var leafCert: SecCertificate?
            SecIdentityCopyCertificate(secIdentity, &leafCert)
            guard let resolvedLeaf = leafCert else {
                throw OCSPCodecError.unreadableP12
            }
            let leafDER = SecCertificateCopyData(resolvedLeaf) as Data
            var chainDERs: [Data] = []
            if let rawChain = first[kSecImportItemCertChain as String] as? [AnyObject] {
                for element in rawChain {
                    let certRef = unsafeBitCast(element, to: SecCertificate.self)
                    let certDER = SecCertificateCopyData(certRef) as Data
                    if certDER != leafDER && !chainDERs.contains(certDER) {
                        chainDERs.append(certDER)
                    }
                }
            }
            return OCSPP12Material(leafDER: leafDER, chainDERs: chainDERs)
        }

        // OpenSSL 3 PBES2 fallback: immediately scrub and free the parsed RSA key buffer.
        var certBuf = sayo_buf()
        var keyBuf = sayo_buf()
        let rc = data.withUnsafeBytes { raw in
            sayo_p12_parse(raw.bindMemory(to: UInt8.self).baseAddress, data.count, password, &certBuf, &keyBuf)
        }
        defer {
            if let keyPtr = keyBuf.data {
                memset(keyPtr, 0, keyBuf.len)
            }
            sayo_buf_free(&certBuf)
            sayo_buf_free(&keyBuf)
        }
        if rc == -2 {
            throw OCSPCodecError.wrongP12Password
        }
        guard rc == 0, let certPtr = certBuf.data, certBuf.len > 0 else {
            throw OCSPCodecError.unreadableP12
        }
        let leafDER = Data(bytes: certPtr, count: certBuf.len)
        return OCSPP12Material(leafDER: leafDER, chainDERs: [])
    }

    // MARK: - X.509 Parsing & Issuer Chain Resolution

    nonisolated static func parseCertificate(_ der: Data) throws -> ParsedX509Certificate {
        var outer = DERCursor(data: der)
        guard let certSeq = outer.nextItem(), certSeq.tag == 0x30 else {
            throw OCSPCodecError.invalidCertificateDER
        }
        var certBody = DERCursor(data: certSeq.value)
        guard let tbsSeq = certBody.nextItem(), tbsSeq.tag == 0x30 else {
            throw OCSPCodecError.invalidCertificateDER
        }
        var tbs = DERCursor(data: tbsSeq.value)
        guard var current = tbs.nextItem() else {
            throw OCSPCodecError.invalidCertificateDER
        }
        if current.tag == 0xA0 {
            guard let afterVersion = tbs.nextItem() else {
                throw OCSPCodecError.invalidCertificateDER
            }
            current = afterVersion
        }
        guard current.tag == 0x02, !current.value.isEmpty else {
            throw OCSPCodecError.invalidCertificateDER
        }
        let serialTLV = current.rawTLV
        let serialBytes = canonicalIntegerBytes(current.value)

        guard let sigAlg = tbs.nextItem(), sigAlg.tag == 0x30,
              let issuer = tbs.nextItem(), issuer.tag == 0x30,
              let validity = tbs.nextItem(), validity.tag == 0x30,
              let subject = tbs.nextItem(), subject.tag == 0x30,
              let spki = tbs.nextItem(), spki.tag == 0x30 else {
            throw OCSPCodecError.invalidCertificateDER
        }

        let (notBefore, notAfter) = try parseValidity(validity.value)
        let spkiKeyBytes = try parseSPKIBitString(spki.value)

        var responderURL: URL?
        while let extra = tbs.nextItem() {
            if extra.tag == 0xA3 {
                responderURL = extractOCSPURL(fromExtensionsWrapper: extra.value)
            }
        }

        return ParsedX509Certificate(
            serialBytes: serialBytes,
            serialTLV: serialTLV,
            issuerTLV: issuer.rawTLV,
            subjectTLV: subject.rawTLV,
            spkiKeyBytes: spkiKeyBytes,
            notBefore: notBefore,
            notAfter: notAfter,
            ocspResponderURL: responderURL
        )
    }

    nonisolated static func resolveIssuerDER(forLeaf leafDER: Data,
                                             parsedLeaf: ParsedX509Certificate? = nil,
                                             candidateChain: [Data] = []) -> (issuerDER: Data, fromAppleChain: Bool)? {
        guard let leaf = try? (parsedLeaf ?? parseCertificate(leafDER)) else {
            return nil
        }
        for candidate in candidateChain {
            if let parsed = try? parseCertificate(candidate),
               parsed.subjectTLV == leaf.issuerTLV {
                return (candidate, false)
            }
        }
        let appleChain = SayoCore.appleChain(leafDER)
        for appleCert in appleChain {
            if let parsed = try? parseCertificate(appleCert),
               parsed.subjectTLV == leaf.issuerTLV {
                return (appleCert, true)
            }
        }
        if leaf.subjectTLV == leaf.issuerTLV {
            return (leafDER, false)
        }
        return nil
    }

    // MARK: - RFC 6960 DER OCSP Request & Response

    nonisolated static func buildRequest(leafDER: Data,
                                         issuerDER: Data,
                                         allowAppleDefaultURL: Bool = false) throws -> BuiltOCSPRequest {
        let leaf = try parseCertificate(leafDER)
        let issuer = try parseCertificate(issuerDER)
        guard leaf.issuerTLV == issuer.subjectTLV else {
            throw OCSPCodecError.issuerMismatch
        }
        let responderURL: URL
        if let explicitURL = leaf.ocspResponderURL {
            responderURL = explicitURL
        } else if allowAppleDefaultURL, let fallback = URL(string: appleFallbackOCSPURL) {
            responderURL = fallback
        } else {
            throw OCSPCodecError.missingResponderURL
        }

        let nameHash = Data(Insecure.SHA1.hash(data: issuer.subjectTLV))
        let keyHash = Data(Insecure.SHA1.hash(data: issuer.spkiKeyBytes))

        let hashAlg = derTLV(tag: 0x30, value: derTLV(tag: 0x06, value: sha1OIDBytes) + Data([0x05, 0x00]))
        let certIDBody = hashAlg
            + derTLV(tag: 0x04, value: nameHash)
            + derTLV(tag: 0x04, value: keyHash)
            + leaf.serialTLV
        let certIDSeq = derTLV(tag: 0x30, value: certIDBody)
        let singleRequest = derTLV(tag: 0x30, value: certIDSeq)
        let requestList = derTLV(tag: 0x30, value: singleRequest)
        let tbsRequest = derTLV(tag: 0x30, value: requestList)
        let outerRequest = derTLV(tag: 0x30, value: tbsRequest)

        let certID = OCSPCertID(
            issuerNameHash: nameHash,
            issuerKeyHash: keyHash,
            serialBytes: leaf.serialBytes,
            serialTLV: leaf.serialTLV
        )
        return BuiltOCSPRequest(derBytes: outerRequest, responderURL: responderURL, certID: certID)
    }

    nonisolated static func parseResponse(_ data: Data,
                                          expectedCertID: OCSPCertID? = nil) -> OCSPCertificateStatus {
        var root = DERCursor(data: data)
        guard let outerSeq = root.nextItem(), outerSeq.tag == 0x30 else {
            return .unknown(diagnostic: "Malformed OCSP DER response.")
        }
        var respCursor = DERCursor(data: outerSeq.value)
        guard let statusItem = respCursor.nextItem(),
              statusItem.tag == 0x0A,
              let statusCode = statusItem.value.first else {
            return .unknown(diagnostic: "Malformed OCSP response status.")
        }
        guard statusCode == 0 else {
            return .unknown(diagnostic: responderStatusDiagnostic(statusCode))
        }
        guard let responseBytesWrapper = respCursor.nextItem(), responseBytesWrapper.tag == 0xA0 else {
            return .unknown(diagnostic: "OCSP response omitted responseBytes.")
        }
        var rbOuter = DERCursor(data: responseBytesWrapper.value)
        guard let rbSeq = rbOuter.nextItem(), rbSeq.tag == 0x30 else {
            return .unknown(diagnostic: "Malformed OCSP responseBytes sequence.")
        }
        var rbCursor = DERCursor(data: rbSeq.value)
        guard let responseType = rbCursor.nextItem(),
              responseType.tag == 0x06,
              responseType.value == basicOCSPResponseOID,
              let basicOctets = rbCursor.nextItem(),
              basicOctets.tag == 0x04 else {
            return .unknown(diagnostic: "Unsupported OCSP response type.")
        }
        return parseBasicResponse(basicOctets.value, expectedCertID: expectedCertID)
    }

    // MARK: - Private ASN.1 DER Helpers

    nonisolated private static func parseBasicResponse(_ data: Data,
                                                       expectedCertID: OCSPCertID?) -> OCSPCertificateStatus {
        var basicOuter = DERCursor(data: data)
        guard let basicSeq = basicOuter.nextItem(), basicSeq.tag == 0x30 else {
            return .unknown(diagnostic: "Malformed BasicOCSPResponse.")
        }
        var basicCursor = DERCursor(data: basicSeq.value)
        guard let tbsData = basicCursor.nextItem(), tbsData.tag == 0x30 else {
            return .unknown(diagnostic: "Malformed OCSP ResponseData.")
        }
        var tbs = DERCursor(data: tbsData.value)
        guard var field = tbs.nextItem() else {
            return .unknown(diagnostic: "Empty OCSP ResponseData.")
        }
        if field.tag == 0xA0 {
            guard let nextField = tbs.nextItem() else {
                return .unknown(diagnostic: "Truncated OCSP ResponseData.")
            }
            field = nextField
        }
        guard field.tag == 0xA1 || field.tag == 0xA2,
              let producedAtItem = tbs.nextItem(),
              producedAtItem.tag == 0x18 || producedAtItem.tag == 0x17,
              let responsesSeq = tbs.nextItem(),
              responsesSeq.tag == 0x30 else {
            return .unknown(diagnostic: "Malformed OCSP ResponseData fields.")
        }

        var responses = DERCursor(data: responsesSeq.value)
        var sawAnySingle = false
        while let single = responses.nextItem() {
            guard single.tag == 0x30 else {
                return .unknown(diagnostic: "Malformed OCSP SingleResponse.")
            }
            sawAnySingle = true
            var singleCursor = DERCursor(data: single.value)
            guard let certIDItem = singleCursor.nextItem(), certIDItem.tag == 0x30,
                  let statusItem = singleCursor.nextItem() else {
                return .unknown(diagnostic: "Truncated OCSP SingleResponse.")
            }
            if let expectedCertID, !certIDMatches(certIDItem.value, expected: expectedCertID) {
                continue
            }
            return decodeCertStatus(statusItem)
        }
        if sawAnySingle && expectedCertID != nil {
            return .unknown(diagnostic: "OCSP response CertID did not match the queried certificate.")
        }
        return .unknown(diagnostic: "OCSP response contained no certificate status entries.")
    }

    nonisolated private static func certIDMatches(_ certIDContent: Data, expected: OCSPCertID) -> Bool {
        var cursor = DERCursor(data: certIDContent)
        guard let algSeq = cursor.nextItem(), algSeq.tag == 0x30,
              let nameHash = cursor.nextItem(), nameHash.tag == 0x04,
              let keyHash = cursor.nextItem(), keyHash.tag == 0x04,
              let serial = cursor.nextItem(), serial.tag == 0x02 else {
            return false
        }
        guard canonicalIntegerBytes(serial.value) == expected.serialBytes else {
            return false
        }
        var algCursor = DERCursor(data: algSeq.value)
        if let algOID = algCursor.nextItem(), algOID.tag == 0x06, algOID.value == sha1OIDBytes {
            return nameHash.value == expected.issuerNameHash && keyHash.value == expected.issuerKeyHash
        }
        return true
    }

    nonisolated private static func decodeCertStatus(_ statusItem: DERItem) -> OCSPCertificateStatus {
        switch statusItem.tag {
        case 0x80:
            return .valid
        case 0xA1:
            var revCursor = DERCursor(data: statusItem.value)
            if let timeItem = revCursor.nextItem(),
               let parsedDate = parseASN1Time(tag: timeItem.tag, bytes: timeItem.value) {
                return .revoked(reason: parsedDate)
            }
            return .revoked(reason: nil)
        case 0x82, 0xA2:
            return .unknown(diagnostic: "OCSP responder reported unknown status for this certificate.")
        default:
            return .unknown(diagnostic: "Unrecognized OCSP CertStatus tag.")
        }
    }

    nonisolated private static func responderStatusDiagnostic(_ code: UInt8) -> String {
        switch code {
        case 1: return "OCSP responder rejected malformed request (malformedRequest, status 1)."
        case 2: return "OCSP responder reported internal error (internalError, status 2)."
        case 3: return "OCSP responder busy — try again shortly (tryLater, status 3)."
        case 5: return "OCSP responder requires signed request (sigRequired, status 5)."
        case 6: return "OCSP responder unauthorized for this certificate (unauthorized, status 6)."
        default: return "OCSP responder returned status \(code)."
        }
    }

    nonisolated private static func extractOCSPURL(fromExtensionsWrapper wrapperValue: Data) -> URL? {
        var wrapper = DERCursor(data: wrapperValue)
        guard let extsSeq = wrapper.nextItem(), extsSeq.tag == 0x30 else { return nil }
        var exts = DERCursor(data: extsSeq.value)
        while let extItem = exts.nextItem() {
            guard extItem.tag == 0x30 else { continue }
            var extCursor = DERCursor(data: extItem.value)
            guard let oid = extCursor.nextItem(), oid.tag == 0x06, oid.value == aiaExtensionOID,
                  var nextField = extCursor.nextItem() else { continue }
            if nextField.tag == 0x01 {
                guard let octets = extCursor.nextItem() else { continue }
                nextField = octets
            }
            guard nextField.tag == 0x04 else { continue }
            var octetCursor = DERCursor(data: nextField.value)
            guard let aiaSeq = octetCursor.nextItem(), aiaSeq.tag == 0x30 else { continue }
            var aia = DERCursor(data: aiaSeq.value)
            while let desc = aia.nextItem() {
                guard desc.tag == 0x30 else { continue }
                var descCursor = DERCursor(data: desc.value)
                guard let method = descCursor.nextItem(), method.tag == 0x06,
                      method.value == ocspAccessMethodOID,
                      let location = descCursor.nextItem(), location.tag == 0x86,
                      let rawString = String(data: location.value, encoding: .utf8) else { continue }
                let trimmed = rawString.trimmingCharacters(in: .whitespacesAndNewlines)
                if let comps = URLComponents(string: trimmed),
                   let scheme = comps.scheme?.lowercased(),
                   ["http", "https"].contains(scheme),
                   let host = comps.host, !host.isEmpty,
                   let validURL = comps.url {
                    return validURL
                }
            }
        }
        return nil
    }

    nonisolated private static func parseValidity(_ content: Data) throws -> (Date, Date) {
        var cursor = DERCursor(data: content)
        guard let startItem = cursor.nextItem(),
              let endItem = cursor.nextItem(),
              let notBefore = parseASN1Time(tag: startItem.tag, bytes: startItem.value),
              let notAfter = parseASN1Time(tag: endItem.tag, bytes: endItem.value) else {
            throw OCSPCodecError.invalidCertificateDER
        }
        return (notBefore, notAfter)
    }

    nonisolated private static func parseSPKIBitString(_ content: Data) throws -> Data {
        var cursor = DERCursor(data: content)
        guard let alg = cursor.nextItem(), alg.tag == 0x30,
              let bits = cursor.nextItem(), bits.tag == 0x03, bits.value.count >= 2 else {
            throw OCSPCodecError.invalidCertificateDER
        }
        return Data(bits.value.dropFirst())
    }
}
