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
