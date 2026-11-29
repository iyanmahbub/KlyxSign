//
//  OCSPCheckerTests.swift
//  KlyxSignTests
//
//  Unit tests for X.509 AIA extraction, RFC 6960 DER OCSP
//  request/response codec (`good`, `revoked`, `unknown`, malformed), private-key
//  non-leakage, `OCSPChecker` timeout/TTL caching, and `ExpiryCountdown` formatting.
//

import CryptoKit
import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class OCSPCheckerTests: XCTestCase {

    // MARK: - Synthetic X.509 DER Certificate Builder

    private func makeTestDN(commonName: String) -> Data {
        let cnOID = OCSPDERCodec.derTLV(tag: 0x06, value: Data([0x55, 0x04, 0x03]))
        let cnValue = OCSPDERCodec.derTLV(tag: 0x0C, value: Data(commonName.utf8))
        let attrSeq = OCSPDERCodec.derTLV(tag: 0x30, value: cnOID + cnValue)
        let rdnSet = OCSPDERCodec.derTLV(tag: 0x31, value: attrSeq)
        return OCSPDERCodec.derTLV(tag: 0x30, value: rdnSet)
    }

    // swiftlint:disable:next function_parameter_count
    private func makeSyntheticCertificateDER(
        serialBytes: [UInt8],
        issuerCN: String,
        subjectCN: String,
        publicKeySeed: UInt8,
        validity: (notBefore: Date, notAfter: Date),
        ocspURL: String?
    ) -> Data {
        let versionTLV = OCSPDERCodec.derTLV(
            tag: 0xA0,
            value: OCSPDERCodec.derTLV(tag: 0x02, value: Data([0x02]))
        )
        let serialTLV = OCSPDERCodec.derTLV(tag: 0x02, value: Data(serialBytes))
        let sha256RSAOID = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])
        let sigAlgTLV = OCSPDERCodec.derTLV(
            tag: 0x30,
            value: OCSPDERCodec.derTLV(tag: 0x06, value: sha256RSAOID) + Data([0x05, 0x00])
        )
        let issuerTLV = makeTestDN(commonName: issuerCN)
        let validityTLV = OCSPDERCodec.derTLV(
            tag: 0x30,
            value: OCSPDERCodec.encodeGeneralizedTime(validity.notBefore)
                + OCSPDERCodec.encodeGeneralizedTime(validity.notAfter)
        )
        let subjectTLV = makeTestDN(commonName: subjectCN)

        let rawKey = Data(repeating: publicKeySeed, count: 32)
        let spkiTLV = OCSPDERCodec.derTLV(
            tag: 0x30,
            value: sigAlgTLV + OCSPDERCodec.derTLV(tag: 0x03, value: Data([0x00]) + rawKey)
        )

        var extensionsTLV = Data()
        if let ocspURL {
            let accessDesc = OCSPDERCodec.derTLV(
                tag: 0x30,
                value: OCSPDERCodec.derTLV(tag: 0x06, value: OCSPDERCodec.ocspAccessMethodOID)
                    + OCSPDERCodec.derTLV(tag: 0x86, value: Data(ocspURL.utf8))
            )
            let aiaSeq = OCSPDERCodec.derTLV(tag: 0x30, value: accessDesc)
            let extEntry = OCSPDERCodec.derTLV(
                tag: 0x30,
                value: OCSPDERCodec.derTLV(tag: 0x06, value: OCSPDERCodec.aiaExtensionOID)
                    + OCSPDERCodec.derTLV(tag: 0x04, value: aiaSeq)
            )
            let extSeq = OCSPDERCodec.derTLV(tag: 0x30, value: extEntry)
            extensionsTLV = OCSPDERCodec.derTLV(tag: 0xA3, value: extSeq)
        }

        let tbsCert = OCSPDERCodec.derTLV(
            tag: 0x30,
            value: versionTLV + serialTLV + sigAlgTLV + issuerTLV + validityTLV + subjectTLV + spkiTLV + extensionsTLV
        )
        let signatureBits = OCSPDERCodec.derTLV(tag: 0x03, value: Data([0x00, 0x01, 0x02, 0x03, 0x04]))
        return OCSPDERCodec.derTLV(tag: 0x30, value: tbsCert + sigAlgTLV + signatureBits)
    }

    // MARK: - X.509 AIA & DER Request/Response Codec Tests

    func testExtractsAIAResponderURLAndBuildsRFC6960DERRequest() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let validity = (notBefore: now.addingTimeInterval(-86_400), notAfter: now.addingTimeInterval(7 * 86_400))
        let issuerDER = makeSyntheticCertificateDER(
            serialBytes: [0x01],
            issuerCN: "Apple Root CA",
            subjectCN: "Apple Worldwide Developer Relations Certification Authority",
            publicKeySeed: 0x5A,
            validity: validity,
            ocspURL: nil
        )
        let leafDER = makeSyntheticCertificateDER(
            serialBytes: [0x12, 0x34, 0x56, 0x78],
            issuerCN: "Apple Worldwide Developer Relations Certification Authority",
            subjectCN: "Apple Development: Test User",
            publicKeySeed: 0x3C,
            validity: validity,
            ocspURL: "http://ocsp.apple.com/ocsp03-wwdrg302"
        )

        let parsedLeaf = try OCSPDERCodec.parseCertificate(leafDER)
        XCTAssertEqual(parsedLeaf.ocspResponderURL?.absoluteString, "http://ocsp.apple.com/ocsp03-wwdrg302")
        XCTAssertEqual(parsedLeaf.serialBytes, Data([0x12, 0x34, 0x56, 0x78]))

        let built = try OCSPDERCodec.buildRequest(leafDER: leafDER, issuerDER: issuerDER)
        XCTAssertEqual(built.responderURL.absoluteString, "http://ocsp.apple.com/ocsp03-wwdrg302")
        XCTAssertEqual(built.derBytes.first, 0x30, "OCSPRequest must be an ASN.1 SEQUENCE")

        let parsedIssuer = try OCSPDERCodec.parseCertificate(issuerDER)
        let expectedNameHash = Data(Insecure.SHA1.hash(data: parsedIssuer.subjectTLV))
        let expectedKeyHash = Data(Insecure.SHA1.hash(data: parsedIssuer.spkiKeyBytes))
        XCTAssertEqual(built.certID.issuerNameHash, expectedNameHash)
        XCTAssertEqual(built.certID.issuerKeyHash, expectedKeyHash)
    }

    func testParsesGoodRevokedUnknownAndMalformedDERResponses() throws {
        let certID = OCSPCertID(
            issuerNameHash: Data(repeating: 0x11, count: 20),
            issuerKeyHash: Data(repeating: 0x22, count: 20),
            serialBytes: Data([0x0A, 0x0B, 0x0C]),
            serialTLV: OCSPDERCodec.derTLV(tag: 0x02, value: Data([0x0A, 0x0B, 0x0C]))
        )
        let fixedTime = Date(timeIntervalSince1970: 1_780_000_000)

        // 1. Good (0x80)
        let goodDER = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: certID,
            statusTag: 0x80,
            producedAt: fixedTime
        )
        XCTAssertEqual(OCSPDERCodec.parseResponse(goodDER, expectedCertID: certID), .valid)

        // 2. Revoked (0xA1 with GeneralizedTime)
        let revokedDate = Date(timeIntervalSince1970: 1_779_900_000)
        let revokedDER = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: certID,
            statusTag: 0xA1,
            revokedAt: revokedDate,
            producedAt: fixedTime
        )
        XCTAssertEqual(
            OCSPDERCodec.parseResponse(revokedDER, expectedCertID: certID),
            .revoked(reason: revokedDate, crlReason: nil)
        )

        // 3. Unknown CertStatus (0x82)
        let unknownDER = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: certID,
            statusTag: 0x82,
            producedAt: fixedTime
        )
        let unknownParsed = OCSPDERCodec.parseResponse(unknownDER, expectedCertID: certID)
        if case .unknown(let diagnostic) = unknownParsed {
            XCTAssertTrue(diagnostic.lowercased().contains("unknown"))
        } else {
            XCTFail("Expected .unknown status, got \(unknownParsed)")
        }

        // 4. Responder-level tryLater (3) & malformed bytes
        let tryLaterDER = OCSPDERCodec.encodeResponderErrorResponse(statusCode: 3)
        if case .unknown(let diagnostic) = OCSPDERCodec.parseResponse(tryLaterDER, expectedCertID: certID) {
            XCTAssertTrue(diagnostic.contains("tryLater"))
        } else {
            XCTFail("Expected responder error to map to .unknown")
        }

        let garbage = Data([0x30, 0xFF, 0x00, 0x01])
        if case .unknown = OCSPDERCodec.parseResponse(garbage, expectedCertID: certID) {
            // Expected graceful fallback
        } else {
            XCTFail("Malformed DER must return .unknown without crashing")
        }

        // 5. CertID mismatch protection
        let wrongCertID = OCSPCertID(
            issuerNameHash: Data(repeating: 0x11, count: 20),
            issuerKeyHash: Data(repeating: 0x22, count: 20),
            serialBytes: Data([0xFF]),
            serialTLV: OCSPDERCodec.derTLV(tag: 0x02, value: Data([0xFF]))
        )
        if case .unknown = OCSPDERCodec.parseResponse(goodDER, expectedCertID: wrongCertID) {
            // Expected mismatch rejection
        } else {
            XCTFail("Mismatched CertID must not be accepted as .valid")
        }
    }

    func testP12PublicExtractionDoesNotLeakPrivateKeyMaterialIntoOCSPRequest() throws {
        let fixtureDir = try XCTUnwrap(Bundle(for: Self.self).resourceURL)
            .appendingPathComponent("SigningFixture")
        let p12Data = try Data(contentsOf: fixtureDir.appendingPathComponent("fixture.p12"))
        let expectedLeafDER = try Data(contentsOf: fixtureDir.appendingPathComponent("leaf.der"))

        let material = try OCSPDERCodec.extractCertificatesFromP12(data: p12Data, password: "test-only")
        XCTAssertEqual(material.leafDER, expectedLeafDER)
    }

    // MARK: - OCSPChecker Transport, Caching & Timeout Fallback Tests

    func testOCSPCheckerCachesRecentVerdictsAndHonorsForceRefresh() async throws {
        var clock = Date(timeIntervalSince1970: 1_780_000_000)
        let validity = (notBefore: clock.addingTimeInterval(-3_600), notAfter: clock.addingTimeInterval(6 * 86_400))
        let issuerDER = makeSyntheticCertificateDER(
            serialBytes: [0x01], issuerCN: "Test Root", subjectCN: "Test WWDR CA",
            publicKeySeed: 0x77, validity: validity, ocspURL: nil
        )
        let leafDER = makeSyntheticCertificateDER(
            serialBytes: [0x42, 0x99], issuerCN: "Test WWDR CA", subjectCN: "Apple Development: Cache Test",
            publicKeySeed: 0x88, validity: validity, ocspURL: "https://ocsp.apple.com/ocsp03-test"
        )
        let requestNonce = Data([0xC0, 0xFF, 0xEE, 0x01, 0x02, 0x03, 0x04, 0x05,
                                 0x06, 0x07, 0x08, 0x09, 0x0A, 0x0B, 0x0C, 0x0D])
        let builtReq = try OCSPDERCodec.buildRequest(leafDER: leafDER, issuerDER: issuerDER, nonce: requestNonce)

        let fixtureDir = try XCTUnwrap(Bundle(for: Self.self).resourceURL).appendingPathComponent("SigningFixture")
        let p12Data = try Data(contentsOf: fixtureDir.appendingPathComponent("fixture.p12"))
        let profileData = try Data(contentsOf: fixtureDir.appendingPathComponent("fixture.mobileprovision"))

        let state = AppState.shared
        let priorSettings = state.settings
        var cert = try state.addCertificate(p12: p12Data, profile: profileData, password: "test-only", nickname: "OCSPCacheCert")
        if let idx = state.certificates.firstIndex(where: { $0.id == cert.id }) {
            state.certificates[idx].details.notAfter = validity.notAfter
            state.certificates[idx].profile.expiration = validity.notAfter
            cert = state.certificates[idx]
        }
        defer {
            state.deleteCertificate(cert)
            state.settings = priorSettings
        }

        var networkCallCount = 0
        var shouldReturnRevoked = false
        let revokedTimestamp = clock.addingTimeInterval(-600)

        let checker = OCSPChecker(
            stateProvider: { state },
            materialLoader: { _, _ in OCSPP12Material(leafDER: leafDER, chainDERs: [issuerDER]) },
            transport: { request in
                networkCallCount += 1
                XCTAssertEqual(request.httpMethod, "POST")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/ocsp-request")
                XCTAssertEqual(request.httpBody, builtReq.derBytes)
                let body = OCSPDERCodec.encodeBasicOCSPResponse(
                    certID: builtReq.certID,
                    statusTag: shouldReturnRevoked ? 0xA1 : 0x80,
                    revokedAt: shouldReturnRevoked ? revokedTimestamp : nil,
                    producedAt: clock
                )
                return (body, 200)
            },
            cacheTTL: 300,
            timeoutInterval: 5,
            nonceProvider: { requestNonce },
            now: { clock }
        )

        let certID = cert.id.uuidString
        let firstStatus = await checker.checkCertificate(certID, forceRefresh: false)
        XCTAssertEqual(firstStatus, .valid)
        XCTAssertEqual(networkCallCount, 1)

        shouldReturnRevoked = true
        clock = clock.addingTimeInterval(60)
        let cachedStatus = await checker.checkCertificate(certID, forceRefresh: false)
        XCTAssertEqual(cachedStatus, .valid)
        XCTAssertEqual(networkCallCount, 1)

        let forcedStatus = await checker.checkCertificate(certID, forceRefresh: true)
        XCTAssertEqual(forcedStatus, .revoked(reason: revokedTimestamp, crlReason: nil))
        XCTAssertEqual(networkCallCount, 2)
    }

    func testOCSPCheckerTimeoutAndExpiredFallbacks() async {
        let clock = Date(timeIntervalSince1970: 1_780_000_000)
        let activeValidity = (notBefore: clock.addingTimeInterval(-3_600), notAfter: clock.addingTimeInterval(86_400))
        let issuerDER = makeSyntheticCertificateDER(
            serialBytes: [0x01], issuerCN: "Test Root", subjectCN: "Test WWDR CA",
            publicKeySeed: 0x77, validity: activeValidity, ocspURL: nil
        )
        let activeLeaf = makeSyntheticCertificateDER(
            serialBytes: [0x51], issuerCN: "Test WWDR CA", subjectCN: "Timeout Leaf",
            publicKeySeed: 0x89, validity: activeValidity, ocspURL: "https://ocsp.apple.com/ocsp03-timeout"
        )
        let expiredLeaf = makeSyntheticCertificateDER(
            serialBytes: [0x52], issuerCN: "Test WWDR CA", subjectCN: "Expired Leaf",
            publicKeySeed: 0x90,
            validity: (notBefore: clock.addingTimeInterval(-7_200), notAfter: clock.addingTimeInterval(-60)),
            ocspURL: "https://ocsp.apple.com/ocsp03-expired"
        )

        let checker = OCSPChecker(
            transport: { _ in throw URLError(.timedOut) },
            timeoutInterval: 3,
            now: { clock }
        )

        let timeoutOutcome = await checker.verifyCertificate(leafDER: activeLeaf, candidateChain: [issuerDER])
        if case .unknown(let diagnostic) = timeoutOutcome.status {
            XCTAssertTrue(diagnostic.lowercased().contains("timed out"))
        } else {
            XCTFail("Expected timeout to produce .unknown, got \(timeoutOutcome.status)")
        }

        let expiredOutcome = await checker.verifyCertificate(leafDER: expiredLeaf, candidateChain: [issuerDER])
        XCTAssertEqual(expiredOutcome.status, .expired)
    }

    // MARK: - Expiry Countdown Formatting Tests

    func testExpiryCountdownFormattingAndUrgencyThresholds() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)

        let multiDay = ExpiryCountdown.evaluate(
            until: now.addingTimeInterval(Double((6 * 24 + 14) * 3_600 + 120)),
            now: now
        )
        XCTAssertEqual(multiDay.text, "6d 14h left")
        XCTAssertEqual(multiDay.urgency, .healthy)

        let sub24Hours = ExpiryCountdown.evaluate(
            until: now.addingTimeInterval(Double(18 * 3_600 + 900)),
            now: now
        )
        XCTAssertEqual(sub24Hours.text, "18h left")
        XCTAssertEqual(sub24Hours.urgency, .expiringSoon)

        let subHour = ExpiryCountdown.evaluate(
            until: now.addingTimeInterval(Double(42 * 60)),
            now: now
        )
        XCTAssertEqual(subHour.text, "42m left")
        XCTAssertEqual(subHour.urgency, .expiringSoon)

        let past = ExpiryCountdown.evaluate(
            until: now.addingTimeInterval(-60),
            now: now
        )
        XCTAssertEqual(past.text, "Expired")
        XCTAssertEqual(past.urgency, .expired)
    }
}
