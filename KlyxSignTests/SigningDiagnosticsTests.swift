import KlyxShared
import XCTest

final class SigningDiagnosticsTests: XCTestCase {

    func testKnownRecoveryFailuresExposeSafeActions() {
        let extensions = SigningDiagnosticPlanner.diagnose(
            .unsupportedAppExtensions(["PlugIns/Share.appex"])
        )
        XCTAssertEqual(extensions.severity, .warning)
        XCTAssertEqual(extensions.action, .stripExtensions)

        let appGroups = SigningDiagnosticPlanner.diagnose(
            .missingAppGroups(["group.example.shared"])
        )
        XCTAssertEqual(appGroups.action, .stripAppGroups)

        let encrypted = SigningDiagnosticPlanner.diagnose(
            .encryptedBinaryWithDetails(
                path: "/private/tmp/Payload/App.app/App",
                bundleID: "org.example.app",
                executableName: "App",
                cryptIDs: [1]
            )
        )
        XCTAssertEqual(encrypted.severity, .blocker)
        XCTAssertNil(encrypted.action)
    }

    func testGenericDiagnosticsMapToAnActionableNextStep() {
        XCTAssertEqual(
            SigningDiagnosticPlanner.diagnose(message: "The selected provisioning profile does not cover the bundle ID.").action,
            .chooseIdentity
        )
        XCTAssertEqual(
            SigningDiagnosticPlanner.diagnose(message: "GrandSlam could not reach the Anisette endpoint.").action,
            .openAppleAccountSettings
        )
        XCTAssertEqual(
            SigningDiagnosticPlanner.diagnose(message: "The pairing tunnel timed out.").action,
            .changeTransport
        )
        XCTAssertEqual(
            SigningDiagnosticPlanner.diagnose(message: "The IPA changed after review. Inspect it again.").action,
            .inspectAgain
        )
        XCTAssertEqual(
            SigningDiagnosticPlanner.diagnose(message: "A temporary internal failure.").action,
            .retry
        )
    }
}
