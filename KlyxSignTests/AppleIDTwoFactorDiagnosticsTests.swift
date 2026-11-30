import XCTest
@testable import KlyxSign

final class AppleIDTwoFactorDiagnosticsTests: XCTestCase {
    func testCodeValidationRequiresSixASCIIDigits() {
        XCTAssertTrue(TwoFactorDiagnostics.isValidCode("004281"))
        XCTAssertFalse(TwoFactorDiagnostics.isValidCode("12345"))
        XCTAssertFalse(TwoFactorDiagnostics.isValidCode("1234567"))
        XCTAssertFalse(TwoFactorDiagnostics.isValidCode("12A456"))
        XCTAssertFalse(TwoFactorDiagnostics.isValidCode("１２３４５６"))
    }

    func testRateLimitDiagnosticWarnsAgainstRepeatedResends() {
        let message = TwoFactorDiagnostics.responseFailure(
            status: 429,
            body: Data(),
            factor: .sms,
            action: "SMS code request"
        )
        XCTAssertTrue(message.contains("rate-limiting"))
        XCTAssertTrue(message.contains("Wait"))
        XCTAssertTrue(message.contains("HTTP 429"))
    }

    func testTrustedDeviceAndSMSFailuresOfferDifferentRecoveryPaths() {
        let trusted = TwoFactorDiagnostics.responseFailure(
            status: 403,
            body: Data(),
            factor: .trustedDevice,
            action: "Trusted-device code request"
        )
        let sms = TwoFactorDiagnostics.responseFailure(
            status: 403,
            body: Data(),
            factor: .sms,
            action: "SMS code request"
        )
        XCTAssertTrue(trusted.contains("SMS fallback"))
        XCTAssertTrue(sms.contains("trusted phone number"))
    }

    func testDiagnosticCodeIsIncludedOnlyWhenSafe() {
        let safe = Data(#"{"error":{"code":"E_RATE_1"}}"#.utf8)
        let message = TwoFactorDiagnostics.responseFailure(
            status: 400,
            body: safe,
            factor: .trustedDevice,
            action: "Code verification"
        )
        XCTAssertTrue(message.contains("E_RATE_1"))

        let unsafe = Data(#"{"error":{"code":"code 123456"}}"#.utf8)
        let unsafeMessage = TwoFactorDiagnostics.responseFailure(
            status: 400,
            body: unsafe,
            factor: .trustedDevice,
            action: "Code verification"
        )
        XCTAssertFalse(unsafeMessage.contains("code 123456"))
    }

    func testLegacyCodeResponseExplainsIncorrectAndSuccessfulCodes() throws {
        let incorrect = try PropertyListSerialization.data(
            fromPropertyList: ["ec": -21669, "em": "Incorrect verification code: 004281"],
            format: .xml,
            options: 0
        )
        let message = try XCTUnwrap(TwoFactorDiagnostics.legacyValidationFailure(body: incorrect))
        XCTAssertTrue(message.contains("newest six-digit code"))
        XCTAssertFalse(message.contains("004281"))

        let accepted = try PropertyListSerialization.data(
            fromPropertyList: ["ec": 0],
            format: .xml,
            options: 0
        )
        XCTAssertNil(TwoFactorDiagnostics.legacyValidationFailure(body: accepted))

        let legacyStringError = try PropertyListSerialization.data(
            fromPropertyList: ["Response": ["Status": ["ec": "-21669"]]],
            format: .xml,
            options: 0
        )
        let stringCodeMessage = try XCTUnwrap(
            TwoFactorDiagnostics.legacyValidationFailure(body: legacyStringError)
        )
        XCTAssertTrue(stringCodeMessage.contains("newest six-digit code"))

        let unknownDictionary = try PropertyListSerialization.data(
            fromPropertyList: ["unexpected": "value"],
            format: .xml,
            options: 0
        )
        XCTAssertNotNil(TwoFactorDiagnostics.legacyValidationFailure(body: unknownDictionary))
    }

    func testGrandSlamEnvelopeFailuresAreReportedEvenWithHTTP200() {
        let incorrectCode = Data(#"{"ec":-21669,"em":"Incorrect verification code 004281"}"#.utf8)
        let message = TwoFactorDiagnostics.responseEnvelopeFailure(
            body: incorrectCode,
            factor: .trustedDevice,
            action: "Code verification"
        )
        XCTAssertTrue(message?.contains("newest six-digit code") == true)
        XCTAssertFalse(message?.contains("004281") ?? false)

        let unsuccessful = Data(#"{"success":false}"#.utf8)
        XCTAssertNotNil(TwoFactorDiagnostics.responseEnvelopeFailure(
            body: unsuccessful,
            factor: .sms,
            action: "Code request"
        ))
        XCTAssertNil(TwoFactorDiagnostics.responseEnvelopeFailure(
            body: Data(#"{"success":true}"#.utf8),
            factor: .sms,
            action: "Code request"
        ))
    }

    func testNetworkTimeoutGetsActionableContext() {
        let timeout = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
        let message = TwoFactorDiagnostics.networkFailure(
            factor: .sms,
            action: "Code verification",
            error: timeout
        )
        XCTAssertTrue(message.contains("SMS"))
        XCTAssertTrue(message.contains("timed out"))
        XCTAssertTrue(message.contains("before requesting another code"))
    }
}
