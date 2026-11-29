import XCTest
@testable import KlyxSign

/// Simulator integration: real ephemeral P12, profile, ARM64 executable and
/// framework. This does not ask Apple for a profile or install on a device.
@MainActor
final class SigningEngineServiceTests: XCTestCase {
    private func fixture() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).resourceURL).appendingPathComponent("SigningFixture")
    }

    func testSelectedPairSignsTheReopenedArchiveWithoutOverwritingItsInput() async throws {
        let files = try fixture()
        let ipa = files.appendingPathComponent("input.ipa")
        let original = try Data(contentsOf: ipa)
        let profile = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        let p12 = try Data(contentsOf: files.appendingPathComponent("fixture.p12"))
        let state = AppState.shared
        let settings = state.settings
        let cert = try state.addCertificate(p12: p12, profile: profile, password: "test-only", nickname: "Fixture")
        defer { state.deleteCertificate(cert); state.settings = settings }
        state.settings.selectedCertificate = cert.id
        state.settings.udid = "fixture-device"
        let service = SigningEngineService()
        let request = ArchiveSignRequest(ipa: ipa, expectedBundleID: "org.example.fixture", certificateID: cert.id)
        let artifact = try await service.sign(request)
        defer { try? FileManager.default.removeItem(at: artifact.url) }
        XCTAssertEqual(service.state, .finished(output: artifact.url))
        XCTAssertEqual(artifact.certificateID, cert.id)
        XCTAssertEqual(artifact.metadata.bundleID, request.expectedBundleID)
        XCTAssertEqual(artifact.metadata.version, "1.2")
        XCTAssertEqual(try Data(contentsOf: ipa), original)
        let attachment = try XCTAttachment(data: Data(contentsOf: artifact.url), uniformTypeIdentifier: "public.zip-archive")
        attachment.name = "routed-signed-fixture.ipa"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Same input, new output. A failed attempt leaves the first one intact.
        state.settings.udid = "another-device"
        do {
            _ = try await service.sign(request)
            XCTFail("The profile does not cover this device")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("UDID"))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.url.path))
    }

    func testNoImplicitFallbackToAnotherIdentity() async throws {
        let request = try ArchiveSignRequest(ipa: fixture().appendingPathComponent("input.ipa"),
                                             expectedBundleID: "org.example.fixture", certificateID: UUID())
        let service = SigningEngineService()
        do {
            _ = try await service.sign(request)
            XCTFail("Unknown identity should be rejected")
        } catch {
            guard case .failed = service.state else { return XCTFail("The failure must reach the UI") }
        }
    }

    func testRejectsWatchOrExtensionBeforeSigningAndAmbiguousRoot() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: work) }
        try SayoCore.unzip(fixture().appendingPathComponent("input.ipa"), to: work)
        let archive = try RoutedArchive(extracted: work)
        XCTAssertEqual(archive.frameworks, ["Frameworks/ExampleKit.framework"])
        for component in ["Watch/Watch.app", "Extensions/Share.appex", "Other/Hidden.appex"] {
            let directory = archive.app.appendingPathComponent(component)
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            XCTAssertThrowsError(try RoutedArchive(extracted: work))
            try fm.removeItem(at: directory.deletingLastPathComponent())
        }
        try fm.createDirectory(at: work.appendingPathComponent("Payload/Other.app"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try RoutedArchive(extracted: work))
    }

    func testProfileAuthorizationIsSpecificToLeafTeamIdentifierDateAndDevice() throws {
        let files = try fixture()
        let bytes = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        let profile = try XCTUnwrap(SayoCore.profilePlist(bytes))
        let leaf = try Data(contentsOf: files.appendingPathComponent("leaf.der"))
        let target = ProfileTarget(bundleID: "org.example.fixture", udid: "fixture-device", needsPush: false)
        try target.validate(profile: profile, leaf: leaf, team: "TESTTEAM")
        XCTAssertThrowsError(try target.validate(profile: profile, leaf: Data(), team: "TESTTEAM"))
        XCTAssertThrowsError(try target.validate(profile: profile, leaf: leaf, team: "OTHER"))
        XCTAssertThrowsError(try target.validate(profile: profile, leaf: leaf, team: "TESTTEAM", now: .distantFuture))
        let push = ProfileTarget(bundleID: target.bundleID, udid: target.udid, needsPush: true)
        XCTAssertThrowsError(try push.validate(profile: profile, leaf: leaf, team: "TESTTEAM"))
        XCTAssertTrue(ProfileTarget.matches(pattern: "TEAM.org.example.*", identifier: "TEAM.org.example.app"))
        XCTAssertFalse(ProfileTarget.matches(pattern: "TEAM.org.example.*", identifier: "TEAM.org.example2.app"))
        XCTAssertFalse(ProfileTarget.matches(pattern: "TEAM.org.*.app", identifier: "TEAM.org.example.app"))
        XCTAssertFalse(ProfileTarget.matches(pattern: "TEAM.org.other", identifier: "TEAM.org.app"))
    }
}
