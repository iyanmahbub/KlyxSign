import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class AppleAccountEnrollmentServiceTests: XCTestCase {
    private let service = AppleAccountEnrollmentService()

    func testDefaultPolicyIsNonDestructiveReuse() {
        XCTAssertEqual(service.defaultConflictPolicy, .reuseExisting)
    }

    func testMatchingOnDevicePrivateKeyIsReused() throws {
        let id = UUID()
        let context = CertificateConflictContext(
            activeCertificates: [certificate(serial: "00:ab:CD")],
            localIdentities: [LocalSigningIdentitySummary(certificateID: id,
                                                          serialNumber: "ABCD",
                                                          expiresAt: Date().addingTimeInterval(86_400),
                                                          hasPrivateKey: true)]
        )

        XCTAssertEqual(try service.resolveCertificateConflict(context, policy: nil),
                       .reuseExisting(certificateID: id))
    }

    func testMissingPrivateKeySurfacesChoicesAndDoesNotAuthorizeRevocation() {
        let context = conflictContext(hasLocalKey: false)

        XCTAssertThrowsError(try service.resolveCertificateConflict(context, policy: nil)) { error in
            guard let portError = error as? PortError,
                  case let .certificateConflict(prompt) = portError else {
                return XCTFail("Expected a structured certificate conflict, got \(error)")
            }
            XCTAssertEqual(prompt.options, [.reuseExisting, .importExistingP12, .useSecondaryAppleID, .revokeAndReplace])
            XCTAssertTrue(prompt.options.contains(.importExistingP12))
            XCTAssertTrue(prompt.options.contains(.useSecondaryAppleID))
            XCTAssertTrue(prompt.options.contains(.revokeAndReplace))
            XCTAssertNil(prompt.matchingIdentityID)
            XCTAssertEqual(prompt.activeCertificates.count, 1)
            XCTAssertTrue(prompt.warning.contains("stops every app"))
        }
        XCTAssertEqual(context.activeCertificates.count, 1,
                       "A conflict check must not revoke or remove the active Apple certificate.")
    }

    func testExplicitRevokeAndReplaceOverrideIsRequired() throws {
        let context = conflictContext(hasLocalKey: false)

        XCTAssertEqual(try service.resolveCertificateConflict(context, policy: .revokeAndReplace),
                       .allowReplacement)
        XCTAssertThrowsError(try service.resolveCertificateConflict(context, policy: .reuseExisting))
    }

    func testPromptUserStillSurfacesStructuredChoiceEvenWhenKeyExists() {
        let context = conflictContext(hasLocalKey: true)

        XCTAssertThrowsError(try service.resolveCertificateConflict(context, policy: .promptUser)) { error in
            guard let portError = error as? PortError,
                  case let .certificateConflict(prompt) = portError else {
                return XCTFail("Expected a structured prompt, got \(error)")
            }
            XCTAssertNotNil(prompt.matchingIdentityID)
            XCTAssertTrue(prompt.options.contains(.reuseExisting))
        }
    }

    private func conflictContext(hasLocalKey: Bool) -> CertificateConflictContext {
        let local = LocalSigningIdentitySummary(certificateID: UUID(),
                                                serialNumber: hasLocalKey ? "external-serial" : "local-other-certificate",
                                                expiresAt: Date().addingTimeInterval(86_400),
                                                hasPrivateKey: hasLocalKey)
        return CertificateConflictContext(activeCertificates: [certificate(serial: "external-serial")],
                                          localIdentities: [local])
    }

    private func certificate(serial: String) -> AppleDevelopmentCertificateSummary {
        AppleDevelopmentCertificateSummary(serialNumber: serial,
                                           machineName: "KlyxSign Dev Mac",
                                           expiresAt: Date().addingTimeInterval(86_400))
    }
}
