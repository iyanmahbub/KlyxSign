//
//  GrandSlamTwoFactorTests.swift
//  KlyxSignTests
//
//  Offline tests for the October 2026 GrandSlam 2FA contract:
//  exact JSON request bytes, legacy trusted-device routing, client-info
//  alignment, and rejection diagnostics. Network fallback transitions live in
//  GrandSlamTwoFactorFallbackTests.swift.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class GrandSlamTwoFactorTests: XCTestCase {

    // MARK: - Request shapes (exact bytes; sortedKeys must not drift)

    func testSMSCodeRequestIsExactSortedJSON() throws {
        let body = try GrandSlamTwoFactorProtocol.body(kind: .sms, step: .requestCode)
        XCTAssertEqual(String(data: body, encoding: .utf8),
                       #"{"mode":"sms","phoneNumber":{"id":1}}"#)
    }

    func testSMSSubmitIsExactSortedJSONWithSecurityCode() throws {
        let body = try GrandSlamTwoFactorProtocol.body(kind: .sms, step: .submitCode, code: "123456")
        XCTAssertEqual(String(data: body, encoding: .utf8),
                       #"{"mode":"sms","phoneNumber":{"id":1},"securityCode":{"code":"123456"}}"#)
    }

    func testTrustedDeviceRequestIsExactSortedJSON() throws {
        let body = try GrandSlamTwoFactorProtocol.body(kind: .trustedDevice, step: .requestCode)
        XCTAssertEqual(String(data: body, encoding: .utf8), #"{"mode":"trustedDevice"}"#)
    }

    func testTrustedDeviceSubmitIsExactSortedJSONWithSecurityCode() throws {
        let body = try GrandSlamTwoFactorProtocol.body(kind: .trustedDevice, step: .submitCode, code: "654321")
        XCTAssertEqual(String(data: body, encoding: .utf8),
                       #"{"mode":"trustedDevice","securityCode":{"code":"654321"}}"#)
    }

    func testRequestCodeNeverSerializesTheCode() throws {
        let body = try GrandSlamTwoFactorProtocol.body(kind: .sms, step: .requestCode, code: "123456")
        XCTAssertNil(String(data: body, encoding: .utf8)?.range(of: "securityCode"))
        XCTAssertNil(String(data: body, encoding: .utf8)?.range(of: "123456"))
    }

    func testSubmitRejectsEmptyAndWhitespaceCodes() {
        XCTAssertThrowsError(try GrandSlamTwoFactorProtocol.body(kind: .sms, step: .submitCode, code: ""))
        XCTAssertThrowsError(try GrandSlamTwoFactorProtocol.body(kind: .sms, step: .submitCode, code: "   "))
    }

    // MARK: - JSON-first routing

    func testJSONPathsAndMethods() {
        XCTAssertEqual(GrandSlamTwoFactorProtocol.sessionPath, "https://gsa.apple.com/auth")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.path(kind: .sms, step: .requestCode),
                       "https://gsa.apple.com/auth/verify/phone")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.path(kind: .sms, step: .submitCode),
                       "https://gsa.apple.com/auth/verify/phone/securitycode")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.path(kind: .trustedDevice, step: .requestCode),
                       "https://gsa.apple.com/auth/verify/trusteddevice")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.path(kind: .trustedDevice, step: .submitCode),
                       "https://gsa.apple.com/auth/verify/trusteddevice/securitycode")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.method(kind: .sms, step: .requestCode), "PUT")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.method(kind: .trustedDevice, step: .requestCode), "PUT")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.method(kind: .sms, step: .submitCode), "POST")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.method(kind: .trustedDevice, step: .submitCode), "POST")
    }

    func testLegacyBagKeysAreAnchored() {
        XCTAssertEqual(GrandSlamTwoFactorProtocol.legacyTrustedDeviceBagKey, "trustedDeviceSecondaryAuth")
        XCTAssertEqual(GrandSlamTwoFactorProtocol.legacyValidateCodeBagKey, "validateCode")
    }

    func testLegacyFallbackIsLimitedToTrustedDeviceAndMissingJSONRoutes() {
        for status in [404, 405, 410] {
            XCTAssertTrue(GrandSlamTwoFactorProtocol.shouldUseLegacyTrustedDeviceFallback(
                kind: .trustedDevice,
                status: status
            ))
            XCTAssertFalse(GrandSlamTwoFactorProtocol.shouldUseLegacyTrustedDeviceFallback(
                kind: .sms,
                status: status
            ))
        }
        for status in [200, 400, 401, 429, 500, 503] {
            XCTAssertFalse(GrandSlamTwoFactorProtocol.shouldUseLegacyTrustedDeviceFallback(
                kind: .trustedDevice,
                status: status
            ))
        }
    }

    func testLegacyTrustedDeviceRequestsUseCompatibilityEndpointsAndHeaders() throws {
        let anisetteHeaders = [
            "X-Mme-Client-Info": "aligned-client",
            "User-Agent": "aligned-agent",
            "X-Apple-I-MD": "md-value"
        ]
        let request = try XCTUnwrap(GrandSlamTwoFactorProtocol.legacyRequest(
            kind: .trustedDevice,
            step: .requestCode,
            anisetteHeaders: anisetteHeaders,
            identityToken: "identity-token"
        ))
        XCTAssertEqual(request.url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceRequestPath)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertNil(request.httpBody)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Mme-Client-Info"), "aligned-client")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "aligned-agent")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Apple-I-MD"), "md-value")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Apple-Identity-Token"), "identity-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/x-xml-plist")
        XCTAssertNil(request.value(forHTTPHeaderField: GrandSlamTwoFactorProtocol.legacySecurityCodeHeader))

        let submit = try XCTUnwrap(GrandSlamTwoFactorProtocol.legacyRequest(
            kind: .trustedDevice,
            step: .submitCode,
            anisetteHeaders: anisetteHeaders,
            identityToken: "identity-token",
            code: "004281"
        ))
        XCTAssertEqual(submit.url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath)
        XCTAssertEqual(submit.httpMethod, "GET")
        XCTAssertNil(submit.httpBody)
        XCTAssertEqual(submit.value(forHTTPHeaderField: GrandSlamTwoFactorProtocol.legacySecurityCodeHeader), "004281")
        XCTAssertFalse(submit.url?.absoluteString.contains("004281") ?? true)
        XCTAssertNil(try GrandSlamTwoFactorProtocol.legacyRequest(
            kind: .sms,
            step: .requestCode,
            anisetteHeaders: anisetteHeaders,
            identityToken: "identity-token"
        ))
        XCTAssertThrowsError(try GrandSlamTwoFactorProtocol.legacyRequest(
            kind: .trustedDevice,
            step: .submitCode,
            anisetteHeaders: anisetteHeaders,
            identityToken: "identity-token",
            code: "12A456"
        ))
    }

    func testLegacyOnlyStatusFamily() {
        XCTAssertTrue(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(404))
        XCTAssertTrue(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(405))
        XCTAssertTrue(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(410))
        XCTAssertFalse(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(200))
        XCTAssertFalse(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(401))
        XCTAssertFalse(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(500))
        XCTAssertFalse(GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(503))
    }

    // MARK: - Client-info alignment

    func testAlignedHeadersCarryBothRequiredFields() {
        let headers = GrandSlamTwoFactorProtocol.alignedHeaders(clientInfo: "Mac-Test/1.0",
                                                                userAgent: "ua/1.0")
        XCTAssertEqual(headers.count, 2)
        XCTAssertTrue(headers.contains(where: { $0.0 == "X-Mme-Client-Info" && $0.1 == "Mac-Test/1.0" }))
        XCTAssertTrue(headers.contains(where: { $0.0 == "User-Agent" && $0.1 == "ua/1.0" }))
    }

    func testAlignedHeadersFallBackToDefaultUserAgent() {
        let headers = GrandSlamTwoFactorProtocol.alignedHeaders(clientInfo: "Mac-Test/1.0", userAgent: "")
        let agent = headers.first(where: { $0.0 == "User-Agent" })
        XCTAssertEqual(agent?.1, AnisetteClientInfo.defaultUserAgent)
    }

    // MARK: - Response envelope

    func testEnvelopeParsesWrappedJSONStatus() throws {
        let data = Data(#"{"Response":{"Status":{"ec":-22406,"em":"stale","au":"trustedDeviceSecondaryAuth"}}}"#.utf8)
        let envelope = try XCTUnwrap(GrandSlamAuthEnvelope.parse(data))
        XCTAssertEqual(envelope.errorCode, -22406)
        XCTAssertEqual(envelope.errorMessage, "stale")
        XCTAssertEqual(envelope.authUpdate, "trustedDeviceSecondaryAuth")
        XCTAssertNil(envelope.successFlag)
    }

    func testEnvelopeParsesFlatPlistRoot() throws {
        let plist: [String: Any] = ["ec": -80045, "em": "machine data", "success": false]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let envelope = try XCTUnwrap(GrandSlamAuthEnvelope.parse(data))
        XCTAssertEqual(envelope.errorCode, -80045)
        XCTAssertEqual(envelope.errorMessage, "machine data")
        XCTAssertEqual(envelope.successFlag, false)
    }

    func testEnvelopeLeavesSuccessFlagNilWhenAbsent() throws {
        let data = Data(#"{"ec":-1}"#.utf8)
        let envelope = try XCTUnwrap(GrandSlamAuthEnvelope.parse(data))
        XCTAssertEqual(envelope.errorCode, -1)
        XCTAssertNil(envelope.successFlag)
    }

    func testEnvelopeRejectsNonDictionaryRoots() {
        XCTAssertNil(GrandSlamAuthEnvelope.parse(Data("[1,2,3]".utf8)))
        XCTAssertNil(GrandSlamAuthEnvelope.parse(Data("not json".utf8)))
        XCTAssertNil(GrandSlamAuthEnvelope.parse(Data()))
    }

    func testEnvelopeRejectsFractionalCodes() {
        XCTAssertNil(GrandSlamAuthEnvelope.parse(Data(#"{"ec":1.5}"#.utf8)))
    }

    // MARK: - Client-info rejection diagnostics

    func testMisalignedCodeFamilyIsPinned() {
        XCTAssertEqual(GrandSlamAuthDiagnostics.misalignedCodes, [-80045, -80046, -45061])
    }

    func testUnexplainedAuthFamilyIsARejection() {
        XCTAssertTrue(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 401, body: Data()))
        XCTAssertTrue(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 500, body: Data()))
        XCTAssertTrue(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 503, body: Data()))
        XCTAssertFalse(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 429, body: Data()))
        XCTAssertFalse(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 200, body: Data()))
    }

    func testExplainedBodiesDecideFirst() throws {
        // An explanatory code outside the misaligned family is NOT a rejection,
        // even under 401/500/503.
        let explained = Data(#"{"ec":-22406}"#.utf8)
        XCTAssertFalse(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 401, body: explained))
        XCTAssertFalse(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 500, body: explained))
        // A misaligned-family code is a rejection on any status.
        let misaligned = Data(#"{"ec":-80045}"#.utf8)
        XCTAssertTrue(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 410, body: misaligned))
        let legacyCode = Data(#"{"ec":-45061}"#.utf8)
        XCTAssertTrue(GrandSlamAuthDiagnostics.isClientInfoRejection(status: 503, body: legacyCode))
    }

    func testRejectionMessagesGuideTheOperator() {
        let missing = GrandSlamAuthDiagnostics.missingClientInfoMessage
        XCTAssertTrue(missing.contains("anisette"))
        XCTAssertTrue(missing.contains("Settings"))
        XCTAssertTrue(missing.contains("October 2026"))

        let rejected = GrandSlamAuthDiagnostics.clientInfoRejectionMessage(status: 500)
        XCTAssertTrue(rejected.contains("HTTP 500"))
        XCTAssertTrue(rejected.contains("client info"))
        XCTAssertTrue(rejected.contains("Settings"))
    }

    func testTwoFactorSessionHeadersAreCaseInsensitiveAndMergeLatestValues() {
        var session = GrandSlamTwoFactorProtocol.sessionHeaders(from: [
            "x-apple-id-session-id": "session-one",
            "SCNT": "scnt-one"
        ])
        XCTAssertTrue(session.isComplete)
        session.merge(GrandSlamTwoFactorProtocol.sessionHeaders(from: [
            "X-Apple-ID-Session-Id": "",
            "scnt": "scnt-two"
        ]))
        XCTAssertEqual(session.sessionID, "session-one")
        XCTAssertEqual(session.scnt, "scnt-two")
        XCTAssertFalse(GrandSlamTwoFactorProtocol.sessionHeaders(from: ["scnt": "only-one"]).isComplete)
    }

    func testTwoFactorHeadersCarryAnisetteIdentityAndSessionValues() {
        let session = GrandSlamTwoFactorProtocol.SessionHeaders(
            sessionID: "session-123",
            scnt: "scnt-456"
        )
        let headers = GrandSlamTwoFactorProtocol.twoFactorHeaders(
            anisetteHeaders: [
                "X-Mme-Client-Info": "aligned-machine",
                "User-Agent": "aligned-agent",
                "X-Apple-I-MD": "md",
                "X-Apple-I-MD-M": "md-m"
            ],
            identityToken: "identity-token",
            session: session
        )
        XCTAssertEqual(headers["X-Mme-Client-Info"], "aligned-machine")
        XCTAssertEqual(headers["User-Agent"], "aligned-agent")
        XCTAssertEqual(headers["X-Apple-I-MD"], "md")
        XCTAssertEqual(headers["X-Apple-Identity-Token"], "identity-token")
        XCTAssertEqual(headers["X-Apple-ID-Session-Id"], "session-123")
        XCTAssertEqual(headers["scnt"], "scnt-456")
        XCTAssertEqual(headers["Content-Type"], "application/json")
        XCTAssertEqual(headers["Accept"], "application/json")
    }

    func testLoginFailuresDistinguishCredentialsLockedAccountsAndUnknownCodes() {
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.loginFailureMessage(errorCode: -20101, errorMessage: "Unauthorized"),
            GrandSlamAuthDiagnostics.badPasswordMessage
        )
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.loginFailureMessage(errorCode: -20209, errorMessage: nil),
            GrandSlamAuthDiagnostics.lockedAccountMessage
        )
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.loginFailureMessage(errorCode: -93210, errorMessage: nil),
            "Apple ID authentication was rejected (GrandSlam error -93210)."
        )
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.loginFailureMessage(errorCode: nil, errorMessage: "A new server detail."),
            "A new server detail."
        )
    }

    func testAppleIDErrorPresenterClassifiesCredentialAndLockCodes() {
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.userFacingMessage(for: KlyxSignError("GrandSlam error -20101")),
            GrandSlamAuthDiagnostics.badPasswordMessage
        )
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.userFacingMessage(for: KlyxSignError("GrandSlam error -20209")),
            GrandSlamAuthDiagnostics.lockedAccountMessage
        )
    }

    func testHTTPLoginDiagnosticPrefersGrandSlamEnvelopeDetails() {
        let invalid = Data(#"{"ec":-20101,"em":"Unauthorized"}"#.utf8)
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.httpFailureMessage(status: 401, body: invalid),
            GrandSlamAuthDiagnostics.badPasswordMessage
        )
        let locked = Data(#"{"ec":-20209}"#.utf8)
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.httpFailureMessage(status: 403, body: locked),
            GrandSlamAuthDiagnostics.lockedAccountMessage
        )
        let unknown = Data(#"{"ec":-93210}"#.utf8)
        XCTAssertEqual(
            GrandSlamAuthDiagnostics.httpFailureMessage(status: 500, body: unknown),
            "Apple ID authentication was rejected (GrandSlam error -93210)."
        )
    }
}
