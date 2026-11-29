import KlyxShared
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
        let (plan, input) = try SmartInstallRouter.plan(for: ipa)
        let request = ArchiveSignRequest(input: input, expectedBundleID: plan.bundleID, certificateID: cert.id)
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

    func testRejectedImportAndDeletionCannotReplaceAnotherIdentity() throws {
        let state = AppState.shared
        let settings = state.settings
        let files = try fixture()
        let profile = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        let p12 = try Data(contentsOf: files.appendingPathComponent("fixture.p12"))
        let first = try state.addCertificate(p12: p12, profile: profile, password: "test-only", nickname: "First")
        defer {
            if state.certificates.contains(where: { $0.id == first.id }) { state.deleteCertificate(first) }
            state.settings = settings
        }
        let second = try state.addCertificate(p12: p12, profile: profile, password: "test-only", nickname: "Second")
        defer { state.deleteCertificate(second) }
        state.settings.selectedCertificate = second.id
        state.deleteCertificate(first)
        let ids = state.certificates.map(\.id)
        XCTAssertThrowsError(try state.addCertificate(p12: p12, profile: profile, password: "invalid", nickname: "Failed"))
        XCTAssertEqual(ids, state.certificates.map(\.id))
        XCTAssertEqual(state.settings.selectedCertificate, second.id)
        XCTAssertNil(Keychain.get("p12." + first.id.uuidString))
        let identity = try state.identity(for: second)
        XCTAssertEqual(identity.certificate, try Data(contentsOf: files.appendingPathComponent("leaf.der")))
    }

    func testNoImplicitFallbackToAnotherIdentity() async throws {
        let (plan, input) = try SmartInstallRouter.plan(for: fixture().appendingPathComponent("input.ipa"))
        let request = ArchiveSignRequest(input: input, expectedBundleID: plan.bundleID, certificateID: UUID())
        let service = SigningEngineService()
        do {
            _ = try await service.sign(request)
            XCTFail("Unknown identity should be rejected")
        } catch {
            guard case .failed = service.state else { return XCTFail("The failure must reach the UI") }
        }
    }

    func testArchiveSnapshotRejectsNonZIPFilesBeforeUnpacking() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let source = work.appendingPathComponent("not-an-ipa.ipa")
        try Data("not a ZIP archive".utf8).write(to: source)
        XCTAssertThrowsError(try ArchiveSnapshot.extract(source, into: work.appendingPathComponent("tree"))) { error in
            XCTAssertTrue(error.localizedDescription.contains("ZIP header"))
        }
        XCTAssertEqual(try Data(contentsOf: source), Data("not a ZIP archive".utf8))
    }

    func testAChangedArchiveCannotReuseItsReview() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let ipa = work.appendingPathComponent("input.ipa")
        try fm.copyItem(at: fixture().appendingPathComponent("input.ipa"), to: ipa)
        let (_, input) = try SmartInstallRouter.plan(for: ipa)
        var changed = try Data(contentsOf: ipa)
        changed.append(0) // Same path and bundle ID, different bytes.
        try changed.write(to: ipa)
        let tree = work.appendingPathComponent("new")
        XCTAssertThrowsError(try ArchiveSnapshot.extract(ipa, into: tree, expected: input.sha256)) { error in
            XCTAssertTrue(error.localizedDescription.contains("changed after review"))
        }
        XCTAssertFalse(fm.fileExists(atPath: tree.path))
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
