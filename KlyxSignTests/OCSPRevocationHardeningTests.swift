//
//  OCSPRevocationHardeningTests.swift
//  KlyxSignTests
//
//  Offline tests for the hardened OCSP path: request nonce round-trips and
//  replay rejection, responder try-next failover with aggregated diagnostics,
//  CRLReason surfacing, nextUpdate parsing, and the stricter cache policy
//  (material-fingerprint invalidation, nextUpdate bounds, sticky revocation).
//

import CryptoKit
import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class OCSPRevocationHardeningTests: XCTestCase {

    // MARK: - Synthetic X.509 DER fixture builder (multi-AIA)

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
        ocspURLs: [String]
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
        if !ocspURLs.isEmpty {
            var accessDescriptions = Data()
            for ocspURL in ocspURLs {
                accessDescriptions += OCSPDERCodec.derTLV(
                    tag: 0x30,
                    value: OCSPDERCodec.derTLV(tag: 0x06, value: OCSPDERCodec.ocspAccessMethodOID)
                        + OCSPDERCodec.derTLV(tag: 0x86, value: Data(ocspURL.utf8))
                )
            }
            let aiaSeq = OCSPDERCodec.derTLV(tag: 0x30, value: accessDescriptions)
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

    private struct Fixture {
        let leafDER: Data
        let issuerDER: Data
        let certID: OCSPCertID
    }

    private func makeFixture(now: Date, ocspURLs: [String]) throws -> Fixture {
        let validity = (notBefore: now.addingTimeInterval(-86_400), notAfter: now.addingTimeInterval(7 * 86_400))
        let issuerDER = makeSyntheticCertificateDER(
            serialBytes: [0x01], issuerCN: "Test Root", subjectCN: "Test WWDR CA",
            publicKeySeed: 0x77, validity: validity, ocspURLs: []
        )
        let leafDER = makeSyntheticCertificateDER(
            serialBytes: [0x42, 0x99], issuerCN: "Test WWDR CA", subjectCN: "Apple Development: Hardening",
            publicKeySeed: 0x88, validity: validity, ocspURLs: ocspURLs
        )
        let issuer = try OCSPDERCodec.parseCertificate(issuerDER)
        let certID = OCSPCertID(
            issuerNameHash: Data(Insecure.SHA1.hash(data: issuer.subjectTLV)),
            issuerKeyHash: Data(Insecure.SHA1.hash(data: issuer.spkiKeyBytes)),
            serialBytes: Data([0x42, 0x99]),
            serialTLV: OCSPDERCodec.derTLV(tag: 0x02, value: Data([0x42, 0x99]))
        )
        return Fixture(leafDER: leafDER, issuerDER: issuerDER, certID: certID)
    }

    // MARK: - Nonce round-trip & replay rejection

    func testRequestCarriesNonceAndResponseEchoIsAccepted() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let fixture = try makeFixture(now: now, ocspURLs: ["https://ocsp.example.test/a"])
        let nonce = Data([0x0A, 0x0B, 0x0C, 0x0D, 0x01, 0x02, 0x03, 0x04,
                          0x05, 0x06, 0x07, 0x08, 0x09, 0x10, 0x11, 0x12])

        let built = try OCSPDERCodec.buildRequest(
            leafDER: fixture.leafDER, issuerDER: fixture.issuerDER, nonce: nonce
        )
        XCTAssertEqual(built.nonce, nonce)
        XCTAssertEqual(built.responderURLs.map(\.absoluteString), ["https://ocsp.example.test/a"])
        XCTAssertNotNil(
            built.derBytes.range(of: OCSPDERCodec.nonceExtensionsTLV(nonce: nonce)),
            "The request must embed the id-pkix-ocsp-nonce extension"
        )

        let body = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0x80, producedAt: now, responseNonce: nonce
        )
        let outcome = OCSPDERCodec.parseResponseOutcome(body, expectedCertID: fixture.certID, expectedNonce: nonce)
        XCTAssertEqual(outcome.status, .valid)
        XCTAssertTrue(outcome.nonceEchoed)
        XCTAssertEqual(outcome.nonceMatched, true)
    }

    func testMismatchedNonceEchoIsRejectedAsPossibleReplay() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let fixture = try makeFixture(now: now, ocspURLs: ["https://ocsp.example.test/a"])
        let sent = Data([0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01, 0x01])
        let replayed = Data([0x02, 0x02, 0x02, 0x02, 0x02, 0x02, 0x02, 0x02])

        let body = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0x80, producedAt: now, responseNonce: replayed
        )
        let outcome = OCSPDERCodec.parseResponseOutcome(body, expectedCertID: fixture.certID, expectedNonce: sent)
        XCTAssertEqual(outcome.nonceMatched, false)
        if case .unknown(let diagnostic) = outcome.status {
            XCTAssertTrue(diagnostic.contains("replay"))
        } else {
            XCTFail("A mismatched nonce echo must never produce a verdict")
        }
    }

    func testMissingNonceEchoIsAcceptedButRecorded() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let fixture = try makeFixture(now: now, ocspURLs: ["https://ocsp.example.test/a"])
        let nonce = Data([0x0A, 0x0B, 0x0C, 0x0D, 0x01, 0x02, 0x03, 0x04,
                          0x05, 0x06, 0x07, 0x08, 0x09, 0x10, 0x11, 0x12])

        let body = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0x80, producedAt: now
        )
        let outcome = OCSPDERCodec.parseResponseOutcome(body, expectedCertID: fixture.certID, expectedNonce: nonce)
        XCTAssertEqual(outcome.status, .valid)
        XCTAssertFalse(outcome.nonceEchoed)
        XCTAssertNil(outcome.nonceMatched)
    }

    // MARK: - CRLReason surfacing & nextUpdate

    func testRevocationReasonSurfacesInStatusAndDetailText() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let fixture = try makeFixture(now: now, ocspURLs: ["https://ocsp.example.test/a"])
        let revokedAt = Date(timeIntervalSince1970: 1_779_900_000)

        let body = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0xA1, revokedAt: revokedAt,
            revokedCRLReason: 1, producedAt: now
        )
        let status = OCSPDERCodec.parseResponseOutcome(body, expectedCertID: fixture.certID).status
        XCTAssertEqual(status, .revoked(reason: revokedAt, crlReason: 1))
        XCTAssertTrue(status.detailText.contains("keyCompromise"))

        let bare = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0xA1, revokedAt: revokedAt, producedAt: now
        )
        let bareStatus = OCSPDERCodec.parseResponseOutcome(bare, expectedCertID: fixture.certID).status
        XCTAssertEqual(bareStatus, .revoked(reason: revokedAt, crlReason: nil))
        XCTAssertFalse(bareStatus.detailText.contains("Reason:"))

        XCTAssertEqual(OCSPCertificateStatus.revocationReasonName(for: 5), "cessationOfOperation")
        XCTAssertEqual(OCSPCertificateStatus.revocationReasonName(for: 99), "code 99")
        XCTAssertNil(OCSPCertificateStatus.revocationReasonName(for: nil))
    }

    func testNextUpdateIsParsedFromSingleResponse() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let nextUpdate = Date(timeIntervalSince1970: 1_780_003_600)
        let fixture = try makeFixture(now: now, ocspURLs: ["https://ocsp.example.test/a"])

        let body = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0x80, producedAt: now, nextUpdate: nextUpdate
        )
        let outcome = OCSPDERCodec.parseResponseOutcome(body, expectedCertID: fixture.certID)
        XCTAssertEqual(outcome.status, .valid)
        XCTAssertEqual(outcome.nextUpdate, nextUpdate)

        let withoutUpdate = OCSPDERCodec.encodeBasicOCSPResponse(
            certID: fixture.certID, statusTag: 0x80, producedAt: now
        )
        XCTAssertNil(OCSPDERCodec.parseResponseOutcome(withoutUpdate, expectedCertID: fixture.certID).nextUpdate)
    }

    // MARK: - Responder try-next failover

    func testResponderFailoverTriesNextAIAResponder() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let first = "https://ocsp.example.test/down"
        let second = "https://ocsp.example.test/up"
        let fixture = try makeFixture(now: now, ocspURLs: [first, second])
        let built = try OCSPDERCodec.buildRequest(leafDER: fixture.leafDER, issuerDER: fixture.issuerDER)

        let actor = OCSPVerificationActor(
            transport: { request in
                if request.url?.absoluteString == first {
                    return (Data(), 503)
                }
                let body = OCSPDERCodec.encodeBasicOCSPResponse(
                    certID: built.certID, statusTag: 0x80, producedAt: now
                )
                return (body, 200)
            },
            cacheTTL: 300,
            timeoutInterval: 5
        )

        let outcome = await actor.verifyCertificate(
            leafDER: fixture.leafDER,
            candidateChain: [fixture.issuerDER],
            now: now,
            nonce: built.nonce
        )
        XCTAssertEqual(outcome.status, .valid)
        XCTAssertEqual(outcome.responderURL, second)
    }

    func testFailoverAggregatesPerResponderDiagnostics() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let first = "https://ocsp.example.test/one"
        let second = "https://ocsp.example.test/two"
        let fixture = try makeFixture(now: now, ocspURLs: [first, second])

        let actor = OCSPVerificationActor(
            transport: { request in
                if request.url?.absoluteString == first {
                    return (Data(), 503)
                }
                throw URLError(.timedOut)
            },
            cacheTTL: 300,
            timeoutInterval: 5
        )

        let outcome = await actor.verifyCertificate(
            leafDER: fixture.leafDER,
            candidateChain: [fixture.issuerDER],
            now: now
        )
        if case .unknown(let diagnostic) = outcome.status {
            XCTAssertTrue(diagnostic.contains(first))
            XCTAssertTrue(diagnostic.contains(second))
            XCTAssertTrue(diagnostic.contains("503"))
            XCTAssertTrue(diagnostic.lowercased().contains("timed out"))
        } else {
            XCTFail("Exhausted responders must aggregate diagnostics into .unknown")
        }
    }

    func testNonceMismatchFallsThroughToNextResponder() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let first = "https://ocsp.example.test/replay"
        let second = "https://ocsp.example.test/honest"
        let fixture = try makeFixture(now: now, ocspURLs: [first, second])
        let sentNonce = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
        let staleNonce = Data([0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11])
        let built = try OCSPDERCodec.buildRequest(
            leafDER: fixture.leafDER, issuerDER: fixture.issuerDER, nonce: sentNonce
        )

        let actor = OCSPVerificationActor(
            transport: { request in
                if request.url?.absoluteString == first {
                    let body = OCSPDERCodec.encodeBasicOCSPResponse(
                        certID: built.certID, statusTag: 0x80, producedAt: now, responseNonce: staleNonce
                    )
                    return (body, 200)
                }
                let body = OCSPDERCodec.encodeBasicOCSPResponse(
                    certID: built.certID, statusTag: 0x80, producedAt: now, responseNonce: sentNonce
                )
                return (body, 200)
            },
            cacheTTL: 300,
            timeoutInterval: 5
        )

        let outcome = await actor.verifyCertificate(
            leafDER: fixture.leafDER,
            candidateChain: [fixture.issuerDER],
            now: now,
            nonce: sentNonce
        )
        XCTAssertEqual(outcome.status, .valid)
        XCTAssertEqual(outcome.responderURL, second, "A replay-suspect responder must not be trusted")
    }

    // MARK: - Stricter cache policy

    func testCacheDropsVerdictWhenMaterialFingerprintChanges() async {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let actor = OCSPVerificationActor(
            transport: { _ in (Data(), 500) },
            cacheTTL: 300,
            timeoutInterval: 5
        )
        let snapshot = CertificateTrustSnapshot(
            certificateID: "cert-1", status: .valid, responderURL: nil, checkedAt: now
        )
        await actor.recordSnapshot(snapshot, materialFingerprint: "fingerprint-a")

        let stale = await actor.cachedSnapshot(
            for: "cert-1", expires: now.addingTimeInterval(86_400), now: now,
            materialFingerprint: "fingerprint-b"
        )
        XCTAssertNil(stale, "A verdict recorded for different material must not be served")

        let dropped = await actor.cachedSnapshot(
            for: "cert-1", expires: now.addingTimeInterval(86_400), now: now,
            materialFingerprint: "fingerprint-a"
        )
        XCTAssertNil(dropped, "A fingerprint mismatch must evict the entry entirely")

        await actor.recordSnapshot(snapshot, materialFingerprint: "fingerprint-a")
        let kept = await actor.cachedSnapshot(
            for: "cert-1", expires: now.addingTimeInterval(86_400), now: now,
            materialFingerprint: "fingerprint-a"
        )
        XCTAssertEqual(kept, snapshot)
    }

    func testValidVerdictIsNotServedPastNextUpdate() async {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let actor = OCSPVerificationActor(
            transport: { _ in (Data(), 500) },
            cacheTTL: 300,
            timeoutInterval: 5
        )
        let snapshot = CertificateTrustSnapshot(
            certificateID: "cert-2", status: .valid, responderURL: nil, checkedAt: now
        )
        await actor.recordSnapshot(snapshot, materialFingerprint: "fp", nextUpdate: now.addingTimeInterval(30))

        let fresh = await actor.cachedSnapshot(
            for: "cert-2", expires: now.addingTimeInterval(86_400), now: now.addingTimeInterval(10),
            materialFingerprint: "fp"
        )
        XCTAssertEqual(fresh, snapshot)

        let stale = await actor.cachedSnapshot(
            for: "cert-2", expires: now.addingTimeInterval(86_400), now: now.addingTimeInterval(45),
            materialFingerprint: "fp"
        )
        XCTAssertNil(stale, "A .valid verdict must never outlive the responder's nextUpdate")
    }

    func testRevokedVerdictIsStickyBeyondCacheTTL() async {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let actor = OCSPVerificationActor(
            transport: { _ in (Data(), 500) },
            cacheTTL: 300,
            timeoutInterval: 5
        )
        let revoked = CertificateTrustSnapshot(
            certificateID: "cert-3",
            status: .revoked(reason: now.addingTimeInterval(-600), crlReason: 4),
            responderURL: nil,
            checkedAt: now
        )
        await actor.recordSnapshot(revoked, materialFingerprint: "fp")

        let longAfter = await actor.cachedSnapshot(
            for: "cert-3", expires: now.addingTimeInterval(86_400), now: now.addingTimeInterval(3_600),
            materialFingerprint: "fp"
        )
        XCTAssertEqual(longAfter, revoked, "Revocation is monotonic and must not soften after the TTL")

        let softVerdict = CertificateTrustSnapshot(
            certificateID: "cert-4", status: .valid, responderURL: nil, checkedAt: now
        )
        await actor.recordSnapshot(softVerdict, materialFingerprint: "fp")
        let expiredTTL = await actor.cachedSnapshot(
            for: "cert-4", expires: now.addingTimeInterval(86_400), now: now.addingTimeInterval(3_600),
            materialFingerprint: "fp"
        )
        XCTAssertNil(expiredTTL, "A .valid verdict must be re-verified after the TTL")
    }

    func testMaterialFingerprintChangesWithLeafDER() {
        let materialA = OCSPP12Material(leafDER: Data([0x01, 0x02, 0x03]), chainDERs: [])
        let materialB = OCSPP12Material(leafDER: Data([0x01, 0x02, 0x04]), chainDERs: [])
        XCTAssertEqual(
            OCSPChecker.materialFingerprint(of: materialA),
            OCSPChecker.materialFingerprint(of: materialA)
        )
        XCTAssertNotEqual(
            OCSPChecker.materialFingerprint(of: materialA),
            OCSPChecker.materialFingerprint(of: materialB)
        )
    }
}
