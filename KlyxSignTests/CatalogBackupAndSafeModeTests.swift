//
//  CatalogBackupAndSafeModeTests.swift
//  KlyxSignTests
//
//  Unit tests for catalog deduplication, guest sandbox backup, and tweak crash guard:
//   1. Multi-source Discover catalog deduplication by `bundleIdentifier`, semantic
//      version ranking (including prereleases), category & search filtering, and
//      per-source fault isolation when one feed is unreachable or malformed.
//   2. Per-guest container `.klyxappbackup` export/restore round-trip, ephemeral
//      `Caches/` and `tmp/` exclusion, SHA-256 tamper rejection, and bundle-ID
//      mismatch rejection without disturbing sibling guests.
//   3. Tweak Safe-Mode rapid-crash threshold detection (2 consecutive <5s crashes)
//      and one-shot launch-without-tweaks bypass while preserving configured tweaks.
//

import CryptoKit
import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class CatalogBackupAndSafeModeTests: XCTestCase {

    // MARK: - 1. Multi-Source Catalog Deduplication & Fault Isolation

    private static let sampleRepositoryFeedJSON = """
    {
      "name": "Klyx Community Feed",
      "apps": [
        {
          "name": "RetroBoy",
          "bundleIdentifier": "com.example.retroboy",
          "developerName": "Pixel Labs",
          "subtitle": "Classic console emulator",
          "category": "Emulators",
          "versions": [
            {
              "version": "1.2.0",
              "date": "2026-08-01",
              "size": 14500000,
              "downloadURL": "https://cdn.example.com/retroboy-1.2.0.ipa",
              "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
            },
            {
              "version": "1.10.0-beta.1",
              "date": "2026-10-01",
              "size": 15100000,
              "downloadURL": "https://cdn.example.com/retroboy-1.10.0-beta1.ipa"
            }
          ]
        },
        {
          "name": "HexInspector",
          "bundleIdentifier": "com.example.hexinspector",
          "developerName": "Binary Tools",
          "localizedDescription": "Mach-O debugger and hex utility for developers",
          "version": "2.0.1",
          "downloadURL": "https://cdn.example.com/hex-2.0.1.ipa",
          "size": 5200000
        }
      ]
    }
    """

    private static let sampleAlternativeSchemaFeedJSON = """
    {
      "name": "Klyx Mirror",
      "apps": [
        {
          "name": "RetroBoy Emulator",
          "bundleID": "COM.EXAMPLE.RETROBOY",
          "developer": "Pixel Labs",
          "version": "1.10.0",
          "versionDate": "2026-10-15",
          "size": 15250000,
          "down": "https://mirror.example.com/retroboy-1.10.0.ipa",
          "sha256": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        }
      ]
    }
    """

    func testCatalogDeduplicationMergesFeedsAndRanksSemanticVersionsAccurately() throws {
        let feedA = try RepositoryCatalogService.parseFeedData(
            Data(Self.sampleRepositoryFeedJSON.utf8),
            sourceID: "source-klyx-main",
            fallbackName: "Klyx Main"
        )
        let feedB = try RepositoryCatalogService.parseFeedData(
            Data(Self.sampleAlternativeSchemaFeedJSON.utf8),
            sourceID: "source-klyx-mirror",
            fallbackName: "Klyx Mirror"
        )

        let merged = RepositoryCatalogService.mergeCatalogFeeds([feedA, feedB])
        XCTAssertEqual(merged.count, 2, "Case-insensitive bundleIdentifier duplicates must collapse into one card")

        let retro = try XCTUnwrap(merged.first {
            $0.bundleIdentifier.caseInsensitiveCompare("com.example.retroboy") == .orderedSame
        })
        XCTAssertEqual(retro.category, .emulators)
        XCTAssertEqual(retro.offerings.count, 3, "All offerings across sources and older versions must be preserved")

        // SemVer order: 1.10.0 (release) > 1.10.0-beta.1 (prerelease) > 1.2.0 (10 > 2 numerically)
        XCTAssertEqual(retro.offerings.map(\.version), ["1.10.0", "1.10.0-beta.1", "1.2.0"])
        XCTAssertEqual(retro.defaultOffering?.version, "1.10.0")
        XCTAssertEqual(retro.defaultOffering?.sourceName, "Klyx Mirror")
        XCTAssertEqual(
            retro.defaultOffering?.sha256,
            "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        )
        XCTAssertEqual(Set(retro.sourceNames), Set(["Klyx Community Feed", "Klyx Mirror"]))

        // Category inference + fast search across name, developer, and bundle ID
        let hex = try XCTUnwrap(merged.first { $0.bundleIdentifier == "com.example.hexinspector" })
        XCTAssertEqual(hex.category, .developer)
        XCTAssertTrue(hex.matches(category: .all, searchQuery: "Binary Tools"))
        XCTAssertTrue(hex.matches(category: .developer, searchQuery: "hexinspector"))
        XCTAssertFalse(hex.matches(category: .social, searchQuery: ""))
    }

    func testBrokenOrUnreachableFeedIsIsolatedWithoutBreakingHealthyCatalogSources() async throws {
        let suiteName = "com.klyxsign.tests.catalog.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let healthyID = UUID()
        let malformedID = UUID()
        let offlineID = UUID()

        let appState = AppState()
        appState.sources = [
            RepoSource(
                id: healthyID,
                url: "https://healthy.example.com/repo.json",
                name: "Healthy Repo",
                apps: []
            ),
            RepoSource(
                id: malformedID,
                url: "https://broken.example.com/repo.json",
                name: "Malformed Repo",
                apps: []
            ),
            RepoSource(
                id: offlineID,
                url: "https://offline.example.com/repo.json",
                name: "Offline Repo",
                apps: []
            )
        ]

        let service = RepositoryCatalogService(
            stateProvider: { appState },
            defaults: defaults,
            fetcher: { url in
                switch url.host {
                case "healthy.example.com":
                    let payload = """
                    {
                      "name": "Healthy Repo",
                      "apps": [
                        {
                          "name": "ClipBoarder",
                          "bundleIdentifier": "com.example.clipboarder",
                          "developerName": "Klyx Labs",
                          "category": "Utilities",
                          "version": "3.1.0",
                          "size": 2048000,
                          "downloadURL": "https://healthy.example.com/clipboarder.ipa"
                        }
                      ]
                    }
                    """
                    return Data(payload.utf8)
                case "broken.example.com":
                    return Data("{ not-valid-json".utf8)
                default:
                    throw URLError(.cannotConnectToHost)
                }
            }
        )

        let snapshot = await service.refreshCatalog()
        XCTAssertEqual(snapshot.entries.count, 1)
        XCTAssertEqual(snapshot.entries.first?.bundleIdentifier, "com.example.clipboarder")
        XCTAssertEqual(snapshot.entries.first?.category, .utilities)

        let healthByID = Dictionary(uniqueKeysWithValues: snapshot.sourceHealth.map { ($0.id, $0) })
        XCTAssertEqual(healthByID[healthyID.uuidString]?.status, .healthy(appCount: 1))

        XCTAssertTrue(
            matchesStatus(healthByID[malformedID.uuidString]?.status, isDegraded: true),
            "Malformed JSON source should be marked degraded"
        )
        XCTAssertTrue(
            matchesStatus(healthByID[offlineID.uuidString]?.status, isDegraded: false),
            "Offline source should be marked unreachable"
        )
    }

    private func matchesStatus(_ status: CatalogSourceHealthStatus?, isDegraded: Bool) -> Bool {
        guard let status else { return false }
        switch status {
        case .degraded: return isDegraded
        case .unreachable: return !isDegraded
        case .healthy: return false
        }
    }

    // MARK: - 2. Per-Guest Sandbox Backup & Restore (.klyxappbackup)

    func testGuestSandboxBackupExportRestoreRoundTripExcludesCachesAndPreservesOtherGuests() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("klyx-sandbox-backup-\(UUID().uuidString)")
        let guestADir = root.appendingPathComponent("Data/Application/guest-alpha", isDirectory: true)
        let guestBDir = root.appendingPathComponent("Data/Application/guest-beta", isDirectory: true)
        let exportDir = root.appendingPathComponent("Exports", isDirectory: true)
        let workDir = root.appendingPathComponent("Work", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let saveFile = guestADir.appendingPathComponent("Documents/saves/slot1.sav")
        let prefFile = guestADir.appendingPathComponent("Library/Preferences/com.example.alpha.plist")
        let containerMeta = guestADir.appendingPathComponent("KlyxContainerInfo.plist")
        let seeded: [(URL, String)] = [
            (saveFile, "player-level-99"),
            (prefFile, "pref-payload-v1"),
            (guestADir.appendingPathComponent("Library/Caches/transient.bin"), "ephemeral-lib-cache"),
            (guestADir.appendingPathComponent("Caches/top-cache.bin"), "ephemeral-top-cache"),
            (guestADir.appendingPathComponent("tmp/scratch.tmp"), "ephemeral-tmp"),
            (containerMeta, "container-metadata-keep")
        ]
        for (file, payload) in seeded {
            try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(payload.utf8).write(to: file)
        }

        // Populate sibling Guest B so we can assert isolation
        let siblingDoc = guestBDir.appendingPathComponent("Documents/sibling.txt")
        try fm.createDirectory(at: siblingDoc.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("untouched-sibling".utf8).write(to: siblingDoc)

        let fixedDate = Date(timeIntervalSince1970: 1_760_000_000)
        let service = GuestSandboxBackupService(
            targetResolver: { requestedID in
                switch requestedID {
                case "Alpha.app":
                    return GuestSandboxBackupService.ResolvedGuestTarget(
                        guestID: "Alpha.app",
                        bundleID: "com.example.alpha",
                        sandboxRootURL: guestADir
                    )
                case "Beta.app":
                    return GuestSandboxBackupService.ResolvedGuestTarget(
                        guestID: "Beta.app",
                        bundleID: "com.example.beta",
                        sandboxRootURL: guestBDir
                    )
                default:
                    throw GuestSandboxBackupError.guestNotFound(requestedID)
                }
            },
            exportDirectory: exportDir,
            workDirectory: workDir,
            now: { fixedDate }
        )

        let archiveURL = try await service.exportGuestSandbox(guestID: "Alpha.app")
        XCTAssertEqual(archiveURL.pathExtension, "klyxappbackup")

        // Inspect archive contents directly to confirm Caches/ and tmp/ were excluded
        let inspectDir = root.appendingPathComponent("inspect", isDirectory: true)
        try ArchiveExtractor.extractZip(at: archiveURL, to: inspectDir)
        let manifestData = try Data(contentsOf: inspectDir.appendingPathComponent("backup-manifest.json"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(GuestSandboxBackupManifest.self, from: manifestData)

        XCTAssertEqual(manifest.bundleID, "com.example.alpha")
        XCTAssertEqual(manifest.guestID, "Alpha.app")
        XCTAssertEqual(manifest.fileCount, 2)
        XCTAssertEqual(
            Set(manifest.files.map(\.relativePath)),
            Set(["Documents/saves/slot1.sav", "Library/Preferences/com.example.alpha.plist"])
        )
        XCTAssertFalse(fm.fileExists(atPath: inspectDir.appendingPathComponent("Library/Caches").path))
        XCTAssertFalse(fm.fileExists(atPath: inspectDir.appendingPathComponent("tmp").path))

        // Mutate Guest A sandbox to simulate data loss/corruption before restoring
        try Data("corrupted".utf8).write(to: saveFile)
        try fm.removeItem(at: prefFile)

        let report = try await service.restoreGuestSandbox(archiveURL: archiveURL, toGuestID: "Alpha.app")
        XCTAssertEqual(report.restoredFileCount, 2)
        XCTAssertEqual(report.bundleID, "com.example.alpha")

        XCTAssertEqual(try String(contentsOf: saveFile, encoding: .utf8), "player-level-99")
        XCTAssertEqual(try String(contentsOf: prefFile, encoding: .utf8), "pref-payload-v1")
        XCTAssertEqual(try String(contentsOf: containerMeta, encoding: .utf8), "container-metadata-keep")
        XCTAssertEqual(try String(contentsOf: siblingDoc, encoding: .utf8), "untouched-sibling")
    }

    func testGuestSandboxRestoreRejectsSHA256TamperingAndBundleIDMismatchWithoutClobberingLiveData() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("klyx-sandbox-tamper-\(UUID().uuidString)")
        let alphaDir = root.appendingPathComponent("alpha", isDirectory: true)
        let betaDir = root.appendingPathComponent("beta", isDirectory: true)
        let exportDir = root.appendingPathComponent("exports", isDirectory: true)
        let workDir = root.appendingPathComponent("work", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let alphaDoc = alphaDir.appendingPathComponent("Documents/state.json")
        let betaDoc = betaDir.appendingPathComponent("Documents/state.json")
        try fm.createDirectory(at: alphaDoc.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: betaDoc.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"coins\":500}".utf8).write(to: alphaDoc)
        try Data("{\"betaLive\":true}".utf8).write(to: betaDoc)

        let service = GuestSandboxBackupService(
            targetResolver: { guestID in
                if guestID == "Alpha.app" {
                    return GuestSandboxBackupService.ResolvedGuestTarget(
                        guestID: "Alpha.app",
                        bundleID: "com.example.alpha",
                        sandboxRootURL: alphaDir
                    )
                }
                return GuestSandboxBackupService.ResolvedGuestTarget(
                    guestID: "Beta.app",
                    bundleID: "com.example.beta",
                    sandboxRootURL: betaDir
                )
            },
            exportDirectory: exportDir,
            workDirectory: workDir
        )

        let validArchive = try await service.exportGuestSandbox(guestID: "Alpha.app")

        // 1. Bundle ID mismatch rejection when restoring Alpha's backup into Beta
        do {
            _ = try await service.restoreGuestSandbox(archiveURL: validArchive, toGuestID: "Beta.app")
            XCTFail("Expected bundleIDMismatch error")
        } catch let error as GuestSandboxBackupError {
            guard case .bundleIDMismatch(let expected, let actual) = error else {
                return XCTFail("Unexpected error case: \(error)")
            }
            XCTAssertEqual(expected, "com.example.beta")
            XCTAssertEqual(actual, "com.example.alpha")
        }
        XCTAssertEqual(try String(contentsOf: betaDoc, encoding: .utf8), "{\"betaLive\":true}")

        // 2. Tamper with payload inside archive without updating SHA-256 manifest
        let unpacked = root.appendingPathComponent("tamper-unpacked", isDirectory: true)
        try ArchiveExtractor.extractZip(at: validArchive, to: unpacked)
        try Data("{\"coins\":999999}".utf8).write(
            to: unpacked.appendingPathComponent("Documents/state.json")
        )
        let tamperedArchive = root.appendingPathComponent("tampered.klyxappbackup")
        try ArchiveExtractor.createZip(from: unpacked, to: tamperedArchive, compressionLevel: 6)

        // Live Alpha file must remain intact if tampered restore is rejected
        try Data("{\"coins\":777}".utf8).write(to: alphaDoc)

        do {
            _ = try await service.restoreGuestSandbox(archiveURL: tamperedArchive, toGuestID: "Alpha.app")
            XCTFail("Expected checksumMismatch error")
        } catch let error as GuestSandboxBackupError {
            guard case .checksumMismatch(let relativePath, _, _) = error else {
                return XCTFail("Unexpected error case: \(error)")
            }
            XCTAssertEqual(relativePath, "Documents/state.json")
        }
        XCTAssertEqual(try String(contentsOf: alphaDoc, encoding: .utf8), "{\"coins\":777}")
    }

    // MARK: - 3. Tweak Safe-Mode Crash Guard (<5s Twice In A Row)

    func testTweakSafeModeTriggersAfterTwoRapidCrashesAndSkipsTweaksOnceWhilePreservingConfig() throws {
        let suiteA = "com.klyxsign.tests.crashguard.primary.\(UUID().uuidString)"
        let suiteB = "com.klyxsign.tests.crashguard.fallback.\(UUID().uuidString)"
        let primary = try XCTUnwrap(UserDefaults(suiteName: suiteA))
        let fallback = try XCTUnwrap(UserDefaults(suiteName: suiteB))
        defer {
            primary.removePersistentDomain(forName: suiteA)
            fallback.removePersistentDomain(forName: suiteB)
        }

        let guardService = TweakCrashGuardService(defaults: primary, fallbackDefaults: fallback)
        let t0 = Date(timeIntervalSince1970: 1_770_000_000)

        // Crash #1 after 2.1s (<5s) -> count = 1, Safe Mode not yet enabled
        guardService.noteLaunchStarted(
            appIdentifier: "TweakedGuest.app",
            bundleID: "com.example.tweaked",
            displayName: "TweakedGuest",
            hasInjectedTweaks: true,
            at: t0
        )
        let firstCrash = guardService.noteProcessTerminated(
            appIdentifier: "TweakedGuest.app",
            at: t0.addingTimeInterval(2.1)
        )
        XCTAssertEqual(firstCrash?.consecutiveRapidCrashCount, 1)
        XCTAssertEqual(firstCrash?.tweakSafeModeEnabled, false)

        // Crash #2 after 3.8s (<5s) -> count = 2, Safe Mode automatically flagged
        let t1 = t0.addingTimeInterval(10)
        guardService.noteLaunchStarted(
            appIdentifier: "TweakedGuest.app",
            bundleID: "com.example.tweaked",
            displayName: "TweakedGuest",
            hasInjectedTweaks: true,
            at: t1
        )
        let secondCrash = try XCTUnwrap(
            guardService.noteProcessTerminated(
                appIdentifier: "TweakedGuest.app",
                at: t1.addingTimeInterval(3.8)
            )
        )
        XCTAssertEqual(secondCrash.consecutiveRapidCrashCount, 2)
        XCTAssertTrue(secondCrash.tweakSafeModeEnabled)
        XCTAssertEqual(secondCrash.promptTitle, "Safe Mode Available — Launch Without Tweaks")
        XCTAssertEqual(guardService.flaggedRecords().count, 1)

        // User taps "Safe Mode Available — Launch Without Tweaks":
        // one-shot bypass is consumed on the immediate launch, then cleared for future runs.
        guardService.armSafeLaunchWithoutTweaks(for: "TweakedGuest.app")
        XCTAssertTrue(guardService.consumeSafeLaunchBypass(for: "TweakedGuest.app"))
        XCTAssertFalse(
            guardService.consumeSafeLaunchBypass(for: "TweakedGuest.app"),
            "One-shot Safe Mode launch bypass must not permanently erase configured tweaks"
        )

        // A healthy tweaked session (>= 5s) clears the consecutive crash loop
        let t2 = t1.addingTimeInterval(30)
        guardService.noteLaunchStarted(
            appIdentifier: "TweakedGuest.app",
            bundleID: "com.example.tweaked",
            displayName: "TweakedGuest",
            hasInjectedTweaks: true,
            at: t2
        )
        let healthyExit = try XCTUnwrap(
            guardService.noteProcessTerminated(
                appIdentifier: "TweakedGuest.app",
                at: t2.addingTimeInterval(12.0)
            )
        )
        XCTAssertEqual(healthyExit.consecutiveRapidCrashCount, 0)
        XCTAssertFalse(healthyExit.tweakSafeModeEnabled)
    }

    func testUntweakedRapidExitNeverFlagsTweakSafeMode() throws {
        let suite = "com.klyxsign.tests.crashguard.clean.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let guardService = TweakCrashGuardService(defaults: defaults, fallbackDefaults: defaults)
        let start = Date(timeIntervalSince1970: 1_770_010_000)

        for offset in [0.0, 5.0, 10.0] {
            let launchAt = start.addingTimeInterval(offset)
            guardService.noteLaunchStarted(
                appIdentifier: "CleanApp.app",
                bundleID: "com.example.clean",
                displayName: "CleanApp",
                hasInjectedTweaks: false,
                at: launchAt
            )
            _ = guardService.noteProcessTerminated(
                appIdentifier: "CleanApp.app",
                at: launchAt.addingTimeInterval(1.0)
            )
        }

        let record = guardService.record(for: "CleanApp.app")
        XCTAssertEqual(record?.consecutiveRapidCrashCount ?? 0, 0)
        XCTAssertEqual(record?.tweakSafeModeEnabled ?? false, false)
    }
}
