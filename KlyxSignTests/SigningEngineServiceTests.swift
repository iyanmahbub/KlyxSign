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

    private func makeExtension(in app: URL,
                               container: String,
                               name: String,
                               bundleID: String,
                               executableData: Data) throws -> URL {
        let extensionBundle = app.appendingPathComponent("\(container)/\(name).appex", isDirectory: true)
        try FileManager.default.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleExecutable": name,
            "CFBundlePackageType": "XPC!",
            "CFBundleShortVersionString": "1.2",
            "NSExtension": ["NSExtensionPointIdentifier": "com.apple.share-services"]
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: extensionBundle.appendingPathComponent("Info.plist"))
        try executableData.write(to: extensionBundle.appendingPathComponent(name), options: .atomic)
        return extensionBundle
    }

    private func addNestedExtensions(to app: URL, executableData: Data) throws {
        _ = try makeExtension(
            in: app,
            container: "PlugIns",
            name: "Share",
            bundleID: "com.vendor.share",
            executableData: executableData
        )
        _ = try makeExtension(
            in: app,
            container: "Extensions",
            name: "Widget",
            bundleID: "com.vendor.widget",
            executableData: executableData
        )
    }

    func testWildcardProfileRewritesAndSignsNestedExtension() async throws {
        let files = try fixture()
        let rawProfile = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        var profilePlist = try XCTUnwrap(IdentityParser.profilePlist(rawProfile))
        var entitlements = try XCTUnwrap(profilePlist["Entitlements"] as? [String: Any])
        entitlements["application-identifier"] = "TESTTEAM.org.example.*"
        profilePlist["Entitlements"] = entitlements
        let wildcardProfile = try PropertyListSerialization.data(
            fromPropertyList: profilePlist,
            format: .xml,
            options: 0
        )

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("nested-sign-\(UUID().uuidString)")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let inputTree = work.appendingPathComponent("input-tree", isDirectory: true)
        try ArchiveExtractor.extractZip(at: files.appendingPathComponent("input.ipa"), to: inputTree)
        let sourceApp = try SmartInstallRouter.rootApp(in: inputTree)
        let appExecutable = try Data(contentsOf: sourceApp.appendingPathComponent("Example"))
        try addNestedExtensions(to: sourceApp, executableData: appExecutable)

        let ipa = work.appendingPathComponent("nested.ipa")
        try ArchiveExtractor.createZip(from: inputTree, to: ipa, compressionLevel: 1)
        let (plan, reviewed) = try SmartInstallRouter.plan(for: ipa)
        XCTAssertTrue(plan.hasExtensions)

        let state = AppState.shared
        let savedSettings = state.settings
        let p12 = try Data(contentsOf: files.appendingPathComponent("fixture.p12"))
        let certificate = try state.addCertificate(
            p12: p12,
            profile: wildcardProfile,
            password: "test-only",
            nickname: "Nested fixture"
        )
        defer {
            if state.certificates.contains(where: { $0.id == certificate.id }) {
                state.deleteCertificate(certificate)
            }
            state.settings = savedSettings
        }
        state.settings.selectedCertificate = certificate.id
        state.settings.udid = "fixture-device"

        let cloneBundleID = "org.example.fixture.clone"
        let request = ArchiveSignRequest(
            input: reviewed,
            expectedBundleID: plan.bundleID,
            certificateID: certificate.id,
            customBundleID: cloneBundleID
        )
        let artifact = try await SigningEngineService().sign(request)
        defer { try? fm.removeItem(at: artifact.url) }
        XCTAssertEqual(artifact.metadata.bundleID, cloneBundleID)
        let outputTree = work.appendingPathComponent("output-tree", isDirectory: true)
        try ArchiveExtractor.extractZip(at: artifact.url, to: outputTree)
        let outputApp = try SmartInstallRouter.rootApp(in: outputTree)
        let rootInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: outputApp.appendingPathComponent("Info.plist")
        ))
        XCTAssertEqual(rootInfo["CFBundleIdentifier"] as? String, cloneBundleID)
        let outputExtension = outputApp.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        let outputWidget = outputApp.appendingPathComponent("Extensions/Widget.appex", isDirectory: true)
        for (bundle, expectedID) in [
            (outputExtension, "org.example.fixture.clone.share"),
            (outputWidget, "org.example.fixture.clone.widget")
        ] {
            let signedInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
                at: bundle.appendingPathComponent("Info.plist")
            ))
            XCTAssertEqual(signedInfo["CFBundleIdentifier"] as? String, expectedID)
            XCTAssertEqual(
                try Data(contentsOf: bundle.appendingPathComponent("embedded.mobileprovision")),
                wildcardProfile
            )
            XCTAssertTrue(fm.fileExists(atPath: bundle.appendingPathComponent("_CodeSignature/CodeResources").path))
        }
        let rootSeal = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: outputApp.appendingPathComponent("_CodeSignature/CodeResources")
        ))
        let files2 = try XCTUnwrap(rootSeal["files2"] as? [String: Any])
        XCTAssertNotNil(files2["PlugIns/Share.appex"])
        XCTAssertNotNil(files2["Extensions/Widget.appex"])
    }

    func testSigningFailureDetailsPreserveRecoveryErrorsAndAddSourceContext() {
        let recovery = SigningRecoveryError.unsupportedAppExtensions(["PlugIns/Share.appex"])
        let preserved = SigningFailureDetails.wrapping(
            recovery,
            path: "/tmp/input.ipa",
            bundleID: "org.example.app"
        )
        XCTAssertTrue(preserved is SigningRecoveryError)

        let details = SigningFailureDetails.wrapping(
            KlyxSignError("Core/KlyxMachO returned code 4."),
            path: "/tmp/Payload/Example.app/Example",
            bundleID: "org.example.app"
        )
        XCTAssertTrue(details.localizedDescription.contains("Core/KlyxMachO returned code 4"))
        XCTAssertTrue(details.localizedDescription.contains("/tmp/Payload/Example.app/Example"))
        XCTAssertTrue(details.localizedDescription.contains("org.example.app"))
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
        try ArchiveExtractor.extractZip(at: fixture().appendingPathComponent("input.ipa"), to: work)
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
        let profile = try XCTUnwrap(IdentityParser.profilePlist(bytes))
        let leaf = try Data(contentsOf: files.appendingPathComponent("leaf.der"))
        let target = ProfileTarget(bundleID: "org.example.fixture", udid: "fixture-device", needsPush: false)
        try target.validate(profile: profile, leaf: leaf, team: "TESTTEAM")
        XCTAssertThrowsError(try target.validate(profile: profile, leaf: Data(), team: "TESTTEAM")) { error in
            XCTAssertTrue(error.localizedDescription.contains("certificate SHA-1 mismatch"))
            XCTAssertTrue(error.localizedDescription.contains(IdentityParser.certificateSHA1Fingerprint(Data())))
            XCTAssertTrue(error.localizedDescription.contains(IdentityParser.certificateSHA1Fingerprint(leaf)))
        }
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
