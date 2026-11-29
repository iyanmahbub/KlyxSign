//
//  OCSPResponseParsing.swift
//  KlyxSign/Services
//
//  RFC 6960 OCSP *response* side of the codec: BasicOCSPResponse walking,
//  CertStatus decoding with CRLReason surfacing, nextUpdate extraction, and
//  id-pkix-ocsp-nonce echo validation. Split out of `OCSPDERCodec` so each
//  file stays within the lint budget; request building and X.509 parsing
//  remain in `OCSPDERCodec`.
//
//  Nonce policy (deliberate, tested):
//    * every request may carry a nonce;
//    * a response that echoes a nonce MUST echo the exact request value —
//      a mismatch is rejected as a possible replay;
//    * a response that echoes nothing is accepted (RFC 6960 responders may
//      omit it), but the outcome records `nonceEchoed == false` so callers
//      can prefer a responder that does echo.
//

import Foundation
import KlyxShared

/// What a parsed OCSP response said, beyond the bare certificate status.
struct OCSPResponseOutcome: Equatable, Sendable {
    var status: OCSPCertificateStatus
    /// True when any response/single extension carried a nonce.
    var nonceEchoed: Bool
    /// True/False when a nonce was echoed; nil when none was.
    var nonceMatched: Bool?
    /// The responder's nextUpdate, when declared.
    var nextUpdate: Date?
}

extension OCSPDERCodec {

    // MARK: - Nonce Extension (id-pkix-ocsp-nonce, 1.3.6.1.5.5.7.48.1.2)

    /// Wraps nonce bytes into an `Extensions` block carrying id-pkix-ocsp-nonce.
    nonisolated static func nonceExtensionsTLV(nonce: Data) -> Data {
        let nonceOctets = derTLV(tag: 0x04, value: derTLV(tag: 0x04, value: nonce))
        let extensionEntry = derTLV(
            tag: 0x30,
            value: derTLV(tag: 0x06, value: ocspNonceOIDBytes) + nonceOctets
        )
        return derTLV(tag: 0x30, value: extensionEntry)
    }

    /// Extracts every nonce an `Extensions` SEQUENCE carries.
    nonisolated static func nonces(fromExtensions extensionsTLV: Data) -> [Data] {
        var found: [Data] = []
        var outer = DERCursor(data: extensionsTLV)
        guard let extsSeq = outer.nextItem(), extsSeq.tag == 0x30 else { return found }
        var exts = DERCursor(data: extsSeq.value)
        while let entry = exts.nextItem() {
            guard entry.tag == 0x30 else { continue }
            var entryCursor = DERCursor(data: entry.value)
            guard let oid = entryCursor.nextItem(), oid.tag == 0x06,
                  oid.value == ocspNonceOIDBytes,
                  var valueItem = entryCursor.nextItem() else { continue }
            if valueItem.tag == 0x01 {
                // Skip the optional `critical` BOOLEAN.
                guard let octets = entryCursor.nextItem() else { continue }
                valueItem = octets
            }
            guard valueItem.tag == 0x04 else { continue }
            // extnValue holds a DER-encoded Nonce ::= OCTET STRING; tolerate
            // responders that embed the raw bytes without the inner TLV.
            var inner = DERCursor(data: valueItem.value)
            if let wrapped = inner.nextItem(), wrapped.tag == 0x04 {
                found.append(wrapped.value)
            } else {
                found.append(valueItem.value)
            }
        }
        return found
    }

    // MARK: - Response Entry Points

    /// Parses a full OCSP response and validates any echoed nonce against
    /// `expectedNonce`. A mismatched echo downgrades the status to `.unknown`:
    /// a replayed response must never look like a fresh verdict.
    nonisolated static func parseResponseOutcome(_ data: Data,
                                                 expectedCertID: OCSPCertID? = nil,
                                                 expectedNonce: Data? = nil) -> OCSPResponseOutcome {
        let parsed = parseResponseEnvelope(data, expectedCertID: expectedCertID)
        var outcome = parsed.outcome
        if let expectedNonce, outcome.nonceEchoed {
            let allMatched = parsed.echoedNonces.allSatisfy { $0 == expectedNonce }
            outcome.nonceMatched = allMatched
            if !allMatched {
                outcome.status = .unknown(
                    diagnostic: "OCSP response nonce did not match the request (possible replay)."
                )
            }
        }
        return outcome
    }

    /// Back-compat entry point: bare status only.
    nonisolated static func parseResponse(_ data: Data,
                                          expectedCertID: OCSPCertID? = nil) -> OCSPCertificateStatus {
        parseResponseOutcome(data, expectedCertID: expectedCertID).status
    }

    // MARK: - OCSPResponse / BasicOCSPResponse

    private struct ParsedResponse {
        var outcome: OCSPResponseOutcome
        var echoedNonces: [Data]
    }

    nonisolated private static func unverified(_ diagnostic: String) -> ParsedResponse {
        ParsedResponse(
            outcome: OCSPResponseOutcome(
                status: .unknown(diagnostic: diagnostic),
                nonceEchoed: false,
                nonceMatched: nil,
                nextUpdate: nil
            ),
            echoedNonces: []
        )
    }

    nonisolated private static func parseResponseEnvelope(_ data: Data,
                                                          expectedCertID: OCSPCertID?) -> ParsedResponse {
        var root = DERCursor(data: data)
        guard let outerSeq = root.nextItem(), outerSeq.tag == 0x30 else {
            return unverified("Malformed OCSP DER response.")
        }
        var respCursor = DERCursor(data: outerSeq.value)
        guard let statusItem = respCursor.nextItem(),
              statusItem.tag == 0x0A,
              let statusCode = statusItem.value.first else {
            return unverified("Malformed OCSP response status.")
        }
        guard statusCode == 0 else {
            return unverified(responderStatusDiagnostic(statusCode))
        }
        guard let responseBytesWrapper = respCursor.nextItem(), responseBytesWrapper.tag == 0xA0 else {
            return unverified("OCSP response omitted responseBytes.")
        }
        var rbOuter = DERCursor(data: responseBytesWrapper.value)
        guard let rbSeq = rbOuter.nextItem(), rbSeq.tag == 0x30 else {
            return unverified("Malformed OCSP responseBytes sequence.")
        }
        var rbCursor = DERCursor(data: rbSeq.value)
        guard let responseType = rbCursor.nextItem(),
              responseType.tag == 0x06,
              responseType.value == basicOCSPResponseOID,
              let basicOctets = rbCursor.nextItem(),
              basicOctets.tag == 0x04 else {
            return unverified("Unsupported OCSP response type.")
        }
        return parseBasicResponse(basicOctets.value, expectedCertID: expectedCertID)
    }

    nonisolated private static func parseBasicResponse(_ data: Data,
                                                       expectedCertID: OCSPCertID?) -> ParsedResponse {
        var basicOuter = DERCursor(data: data)
        guard let basicSeq = basicOuter.nextItem(), basicSeq.tag == 0x30 else {
            return unverified("Malformed BasicOCSPResponse.")
        }
        var basicCursor = DERCursor(data: basicSeq.value)
        guard let tbsData = basicCursor.nextItem(), tbsData.tag == 0x30 else {
            return unverified("Malformed OCSP ResponseData.")
        }
        var tbs = DERCursor(data: tbsData.value)
        guard var field = tbs.nextItem() else {
            return unverified("Empty OCSP ResponseData.")
        }
        if field.tag == 0xA0 {
            guard let nextField = tbs.nextItem() else {
                return unverified("Truncated OCSP ResponseData.")
            }
            field = nextField
        }
        guard field.tag == 0xA1 || field.tag == 0xA2,
              let producedAtItem = tbs.nextItem(),
              producedAtItem.tag == 0x18 || producedAtItem.tag == 0x17,
              let responsesSeq = tbs.nextItem(),
              responsesSeq.tag == 0x30 else {
            return unverified("Malformed OCSP ResponseData fields.")
        }

        // responseExtensions [1] EXPLICIT Extensions OPTIONAL
        var echoedNonces: [Data] = []
        if let responseExtensions = tbs.nextItem(), responseExtensions.tag == 0xA1 {
            echoedNonces.append(contentsOf: nonces(fromExtensions: responseExtensions.value))
        }

        var responses = DERCursor(data: responsesSeq.value)
        var sawAnySingle = false
        while let single = responses.nextItem() {
            guard single.tag == 0x30 else {
                return unverified("Malformed OCSP SingleResponse.")
            }
            sawAnySingle = true
            var singleCursor = DERCursor(data: single.value)
            guard let certIDItem = singleCursor.nextItem(), certIDItem.tag == 0x30,
                  let statusItem = singleCursor.nextItem() else {
                return unverified("Truncated OCSP SingleResponse.")
            }
            if let expectedCertID, !certIDMatches(certIDItem.value, expected: expectedCertID) {
                continue
            }

            // thisUpdate is required by RFC 6960 and carries no verdict data;
            // consume it so the optional fields behind it can be read.
            var nextUpdate: Date?
            if singleCursor.nextItem() != nil,
               let trailingItem = singleCursor.nextItem() {
                if trailingItem.tag == 0xA0 {
                    var updateTime = DERCursor(data: trailingItem.value)
                    if let timeItem = updateTime.nextItem() {
                        nextUpdate = parseASN1Time(tag: timeItem.tag, bytes: timeItem.value)
                    }
                    if let singleExtensions = singleCursor.nextItem(), singleExtensions.tag == 0xA1 {
                        echoedNonces.append(contentsOf: nonces(fromExtensions: singleExtensions.value))
                    }
                } else if trailingItem.tag == 0xA1 {
                    echoedNonces.append(contentsOf: nonces(fromExtensions: trailingItem.value))
                }
            }

            return ParsedResponse(
                outcome: OCSPResponseOutcome(
                    status: decodeCertStatus(statusItem),
                    nonceEchoed: !echoedNonces.isEmpty,
                    nonceMatched: nil,
                    nextUpdate: nextUpdate
                ),
                echoedNonces: echoedNonces
            )
        }
        if sawAnySingle && expectedCertID != nil {
            return unverified("OCSP response CertID did not match the queried certificate.")
        }
        return unverified("OCSP response contained no certificate status entries.")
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
            // RevokedInfo ::= SEQUENCE { revocationTime GeneralizedTime,
            //                            revocationReason [0] EXPLICIT OPTIONAL }
            var revCursor = DERCursor(data: statusItem.value)
            guard let timeItem = revCursor.nextItem(),
                  let parsedDate = parseASN1Time(tag: timeItem.tag, bytes: timeItem.value) else {
                return .revoked(reason: nil, crlReason: nil)
            }
            var crlReason: Int?
            if let reasonWrapper = revCursor.nextItem(), reasonWrapper.tag == 0xA0 {
                var reasonCursor = DERCursor(data: reasonWrapper.value)
                if let reasonEnum = reasonCursor.nextItem(), reasonEnum.tag == 0x0A {
                    crlReason = reasonEnum.value.first.map { Int($0) }
                }
            }
            return .revoked(reason: parsedDate, crlReason: crlReason)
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
}
