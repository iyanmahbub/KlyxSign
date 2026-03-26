//
//  KeptOriginalsAndRefreshTests.swift
//  KlyxSignTests
//
//  Unit tests for `KeptOriginalsStore` storage cap enforcement,
//  LRU eviction, pinning, SHA-256 verification, and `AppRefreshService` 1-Tap
//  In-Place Refresh preserving saved `SigningOverrides` and handling evicted originals.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class KeptOriginalsAndRefreshTests: XCTestCase {

    private func fixtureDirectory() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).resourceURL)
            .appendingPathComponent("SigningFixture")
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "com.klyxsign.tests.originals.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    private func buildAugmentedFixtureIPA(from baseIPA: URL, in workDir: URL) throws -> URL {
        let fm = FileManager.default
        let unpacked = workDir.appendingPathComponent("unpacked-fixture", isDirectory: true)
        try fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
        try ArchiveExtractor.extractZip(at: baseIPA, to: unpacked)
        let appDir = try SmartInstallRouter.rootApp(in: unpacked)

        let extDir = appDir.appendingPathComponent("PlugIns/ShareWidget.appex", isDirectory: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        try Data("stub-ext".utf8).write(to: extDir.appendingPathComponent("Info.plist"))

        let watchDir = appDir.appendingPathComponent("Watch/WatchCompanion.app", isDirectory: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try Data("stub-watch".utf8).write(to: watchDir.appendingPathComponent("Info.plist"))

        let xcent: [String: Any] = [
            "com.apple.security.application-groups": ["group.com.example.unprovisioned"]
        ]
        let xcentData = try PropertyListSerialization.data(fromPropertyList: xcent, format: .xml, options: 0)
        try xcentData.write(to: appDir.appendingPathComponent("archived-expanded-entitlements.xcent"))

        let outURL = workDir.appendingPathComponent("augmented-original.ipa")
        try ArchiveExtractor.createZip(from: unpacked, to: outURL, compressionLevel: 1)
        return outURL
    }

    // MARK: - KeptOriginalsStore Cap, LRU Eviction, Pinning & SHA-256

    func testDefaultSettingsMatchSpecification() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("originals-defaults-\(UUID().uuidString)")
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: root)
        }

        let store = KeptOriginalsStore(rootDirectory: root, defaults: defaults)
        XCTAssertTrue(store.keepOriginalIPAs)
        XCTAssertEqual(store.keptOriginalsStorageCapBytes, 1_500_000_000)
        XCTAssertEqual(store.usageSummary().usedBytes, 0)
    }

    func testStorageCapEnforcesLRUEvictionWhilePreservingPinnedEntries() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("originals-lru-\(UUID().uuidString)")
        let cacheRoot = work.appendingPathComponent("keptOriginals", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: work)
        }

        var currentClock = Date(timeIntervalSince1970: 1_750_000_000)
        let store = KeptOriginalsStore(
            rootDirectory: cacheRoot,
            defaults: defaults,
            now: { currentClock }
        )
        // Each file is 1,000 bytes; cap allows at most 3 files (3,200 bytes).
        store.keptOriginalsStorageCapBytes = 3_200

        let fileA = work.appendingPathComponent("alpha.ipa")
        let fileB = work.appendingPathComponent("beta.ipa")
        let fileC = work.appendingPathComponent("gamma.ipa")
        let fileD = work.appendingPathComponent("delta.ipa")
        try Data(repeating: 0x41, count: 1_000).write(to: fileA)
        try Data(repeating: 0x42, count: 1_000).write(to: fileB)
        try Data(repeating: 0x43, count: 1_000).write(to: fileC)
        try Data(repeating: 0x44, count: 1_000).write(to: fileD)

        let entryA = try XCTUnwrap(
            store.storeOriginal(from: fileA, bundleID: "com.test.alpha", displayName: "Alpha", version: "1.0")
        )
        currentClock = currentClock.addingTimeInterval(10)
        let entryB = try XCTUnwrap(
            store.storeOriginal(from: fileB, bundleID: "com.test.beta", displayName: "Beta", version: "1.0")
        )
        currentClock = currentClock.addingTimeInterval(10)
        let entryC = try XCTUnwrap(
            store.storeOriginal(from: fileC, bundleID: "com.test.gamma", displayName: "Gamma", version: "1.0")
        )

        // Pin Alpha (oldest created) and touch Beta so Gamma becomes the oldest unpinned?
        // Actually: pin Alpha, touch Gamma -> Beta has the oldest `lastAccessedAt` among unpinned!
        store.setPinned(true, id: entryA.id)
        currentClock = currentClock.addingTimeInterval(20)
        _ = try store.resolveOriginal(sha256Hex: entryC.sha256Hex, bundleID: "com.test.gamma")

        // Verify immutable POSIX 0o444 mode on cached original.
        let alphaCachedURL = store.fileURL(for: entryA)
        let perms = try fm.attributesOfItem(atPath: alphaCachedURL.path)[.posixPermissions] as? Int
        XCTAssertEqual(perms, 0o444)

        // Storing Delta (1,000 bytes) pushes total to 4,000 > 3,200 -> evicts Beta (oldest unpinned).
        currentClock = currentClock.addingTimeInterval(10)
        let entryD = try XCTUnwrap(
            store.storeOriginal(from: fileD, bundleID: "com.test.delta", displayName: "Delta", version: "1.0")
        )

        let remainingIDs = Set(store.entries().map(\.id))
        XCTAssertTrue(remainingIDs.contains(entryA.id), "Pinned entry Alpha must never be LRU-evicted")
        XCTAssertFalse(remainingIDs.contains(entryB.id), "Least-recently-used unpinned entry Beta must be evicted")
        XCTAssertTrue(remainingIDs.contains(entryC.id), "Recently accessed entry Gamma must remain")
        XCTAssertTrue(remainingIDs.contains(entryD.id), "Newly stored entry Delta must remain")
        XCTAssertLessThanOrEqual(store.usageSummary().usedBytes, 3_200)
    }

    func testSHA256IntegrityVerificationDetectsCorruptionAndRemovesTamperedFile() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("originals-sha-\(UUID().uuidString)")
        let cacheRoot = work.appendingPathComponent("keptOriginals", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: work)
        }

        let store = KeptOriginalsStore(rootDirectory: cacheRoot, defaults: defaults)
        let sourceIPA = work.appendingPathComponent("clean.ipa")
        let cleanPayload = Data("immutable-original-ipa-payload".utf8)
        try cleanPayload.write(to: sourceIPA)

        let stored = try XCTUnwrap(
            store.storeOriginal(from: sourceIPA, bundleID: "com.test.clean", displayName: "Clean", version: "2.0")
        )
        let verified = try store.resolveOriginal(
            sha256Hex: stored.sha256Hex,
            bundleID: "com.test.clean",
            appID: "app-1",
            appName: "Clean"
        )
        XCTAssertEqual(verified.entry.sha256Hex, stored.sha256Hex)

        // Tamper with the cached file on disk.
        let cachedURL = store.fileURL(for: stored)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cachedURL.path)
        try Data("corrupted-bytes".utf8).write(to: cachedURL)

        XCTAssertThrowsError(
            try store.resolveOriginal(
                sha256Hex: stored.sha256Hex,
                bundleID: "com.test.clean",
                appID: "app-1",
                appName: "Clean"
            )
        ) { thrown in
            guard let refreshError = thrown as? AppRefreshError,
                  case .originalCorrupted(let appID, let appName, _) = refreshError else {
                return XCTFail("Expected AppRefreshError.originalCorrupted, got \(thrown)")
            }
            XCTAssertEqual(appID, "app-1")
            XCTAssertEqual(appName, "Clean")
            XCTAssertTrue(refreshError.needsIPAPick)
        }
        XCTAssertTrue(store.entries().isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: cachedURL.path))
    }

    // MARK: - 1-Tap In-Place Refresh Preserving Overrides & Evicted Fallback

    func testRefreshSignedAppPreservesOverridesAndReplacesInPlace() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("refresh-inplace-\(UUID().uuidString)")
        let cacheRoot = work.appendingPathComponent("keptOriginals", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let (defaults, suiteName) = try makeIsolatedDefaults()

        let files = try fixtureDirectory()
        let augmentedIPA = try buildAugmentedFixtureIPA(from: files.appendingPathComponent("input.ipa"), in: work)
        let originalBytes = try Data(contentsOf: augmentedIPA)
        let profileData = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        let p12Data = try Data(contentsOf: files.appendingPathComponent("fixture.p12"))

        let state = AppState.shared
        let priorSettings = state.settings
        let priorSigned = state.signed
        let cert = try state.addCertificate(p12: p12Data, profile: profileData, password: "test-only", nickname: "RefreshFixture")
        state.settings.selectedCertificate = cert.id
        state.settings.udid = "fixture-device"

        let store = KeptOriginalsStore(rootDirectory: cacheRoot, defaults: defaults)
        let previousSharedStore = SpringBoardInstallService.shared.keptOriginals
        SpringBoardInstallService.shared.keptOriginals = store
        defer {
            SpringBoardInstallService.shared.keptOriginals = previousSharedStore
            for app in state.signed where !priorSigned.contains(where: { $0.id == app.id }) {
                try? fm.removeItem(at: state.ipaURL(app))
            }
            state.signed = priorSigned
            state.deleteCertificate(cert)
            state.settings = priorSettings
            state.save()
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: work)
        }

        let signing = SigningEngineService(keptOriginals: store)
        let savedOverrides = SigningOverrides(stripAppExtensions: true, stripWatchApp: true, stripAppGroups: true)
        let digest = try ArchiveSnapshot.sha256(of: augmentedIPA)
        let initialRequest = ArchiveSignRequest(
            input: ReviewedIPA(url: augmentedIPA, sha256: digest),
            expectedBundleID: "org.example.fixture",
            certificateID: cert.id,
            overrides: savedOverrides
        )
        let initialArtifact = try await signing.sign(initialRequest)
        let initialRecord = try SpringBoardInstallService.shared.upsertSignedRecord(
            existingAppID: nil, artifact: initialArtifact, requireTunnel: false, state: state
        )
        let cachedEntry = try XCTUnwrap(store.entries().first)
        XCTAssertEqual(try Data(contentsOf: store.fileURL(for: cachedEntry)), originalBytes)

        let refreshService = AppRefreshService(
            dependencies: .init(
                signing: signing,
                keptOriginals: store,
                stateProvider: { state },
                deliveryHandler: { _, _, _ in "In-place refresh delivered in test." }
            )
        )
        let refreshResult = try await refreshService.refreshSignedApp(appID: initialRecord.id.uuidString)
        XCTAssertEqual(refreshResult.appliedOverrides, savedOverrides)

        let updatedRecord = try XCTUnwrap(state.signed.first { $0.id == initialRecord.id })
        XCTAssertNotEqual(updatedRecord.ipaFile, initialRecord.ipaFile)
        XCTAssertFalse(fm.fileExists(atPath: initialArtifact.url.path))

        let checkDir = work.appendingPathComponent("verify-refreshed", isDirectory: true)
        try ArchiveExtractor.extractZip(at: state.ipaURL(updatedRecord), to: checkDir)
        let refreshedApp = try SmartInstallRouter.rootApp(in: checkDir)
        XCTAssertFalse(fm.fileExists(atPath: refreshedApp.appendingPathComponent("PlugIns").path))
        XCTAssertFalse(fm.fileExists(atPath: refreshedApp.appendingPathComponent("Watch").path))
    }

    func testEvictedOriginalFailsGracefullyAndRecoversWithSuppliedIPA() async throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("refresh-evicted-\(UUID().uuidString)")
        let cacheRoot = work.appendingPathComponent("keptOriginals", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let (defaults, suiteName) = try makeIsolatedDefaults()

        let files = try fixtureDirectory()
        let baseIPA = files.appendingPathComponent("input.ipa")
        let profileData = try Data(contentsOf: files.appendingPathComponent("fixture.mobileprovision"))
        let p12Data = try Data(contentsOf: files.appendingPathComponent("fixture.p12"))

        let state = AppState.shared
        let priorSettings = state.settings
        let priorSigned = state.signed
        let cert = try state.addCertificate(p12: p12Data, profile: profileData, password: "test-only", nickname: "EvictFixture")
        state.settings.selectedCertificate = cert.id
        state.settings.udid = "fixture-device"

        let store = KeptOriginalsStore(rootDirectory: cacheRoot, defaults: defaults)
        let previousSharedStore = SpringBoardInstallService.shared.keptOriginals
        SpringBoardInstallService.shared.keptOriginals = store
        defer {
            SpringBoardInstallService.shared.keptOriginals = previousSharedStore
            for app in state.signed where !priorSigned.contains(where: { $0.id == app.id }) {
                try? fm.removeItem(at: state.ipaURL(app))
            }
            state.signed = priorSigned
            state.deleteCertificate(cert)
            state.settings = priorSettings
            state.save()
            defaults.removePersistentDomain(forName: suiteName)
            try? fm.removeItem(at: work)
        }

        let signing = SigningEngineService(keptOriginals: store)
        let digest = try ArchiveSnapshot.sha256(of: baseIPA)
        let initialArtifact = try await signing.sign(
            ArchiveSignRequest(input: ReviewedIPA(url: baseIPA, sha256: digest), expectedBundleID: "org.example.fixture", certificateID: cert.id)
        )
        let record = try SpringBoardInstallService.shared.upsertSignedRecord(
            existingAppID: nil, artifact: initialArtifact, requireTunnel: false, state: state
        )

        store.clearKeptOriginals()
        XCTAssertTrue(store.entries().isEmpty)

        let refreshService = AppRefreshService(
            dependencies: .init(
                signing: signing,
                keptOriginals: store,
                stateProvider: { state },
                deliveryHandler: { _, _, _ in "Recovered." }
            )
        )

        do {
            _ = try await refreshService.refreshSignedApp(appID: record.id.uuidString)
            XCTFail("Expected originalMissing when kept originals were cleared")
        } catch let error as AppRefreshError {
            guard case .originalMissing(let missingID, _, let expectedBundle) = error else {
                return XCTFail("Expected .originalMissing, got \(error)")
            }
            XCTAssertEqual(missingID, record.id.uuidString)
            XCTAssertEqual(expectedBundle, "org.example.fixture")
            XCTAssertTrue(error.needsIPAPick)
        }

        let recovered = try await refreshService.refreshSignedApp(appID: record.id.uuidString, suppliedIPA: baseIPA)
        XCTAssertEqual(recovered.appID, record.id.uuidString)
        XCTAssertEqual(store.entries().count, 1)
    }
}
