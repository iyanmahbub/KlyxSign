import Foundation
import XCTest
@testable import KlyxSign

@MainActor
final class CredentialHandoffDuplicateTests: XCTestCase {
    func testDuplicateRequiresMatchingCertificateAndProvisioningProfile() {
        let profile = makeProfile(expiration: Date(timeIntervalSince1970: 1_900_000_000))
        let existing = CredentialIdentityFingerprint(certificateDER: Data([1, 2, 3]), profile: profile)

        XCTAssertTrue(CredentialHandoffService.isDuplicate(candidate: existing, existing: [existing]))
        XCTAssertFalse(CredentialHandoffService.isDuplicate(
            candidate: CredentialIdentityFingerprint(certificateDER: Data([3, 2, 1]), profile: profile),
            existing: [existing]
        ))
        XCTAssertFalse(CredentialHandoffService.isDuplicate(
            candidate: CredentialIdentityFingerprint(
                certificateDER: existing.certificateDER,
                profile: makeProfile(expiration: Date(timeIntervalSince1970: 2_000_000_000))
            ),
            existing: [existing]
        ))
    }

    private func makeProfile(expiration: Date) -> ProfileDetails {
        ProfileDetails(
            name: "Development Profile",
            teamName: "Example Team",
            teamID: "ABCDE12345",
            appID: "ABCDE12345.com.example.app",
            expiration: expiration,
            creation: Date(timeIntervalSince1970: 1_700_000_000),
            devices: ["DEVICE-1"],
            allDevices: false,
            getTaskAllow: true,
            entitlementKeys: ["application-identifier", "get-task-allow"]
        )
    }
}
