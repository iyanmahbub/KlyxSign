//
//  ContainerRuntimeService.swift
//  KlyxSign
//
//  `ContainerRuntimePort` adapter backed by `GuestRuntimeStore` and `Core/KlyxGuestRuntime`,
//  including kept-original caching, in-place guest bundle updates, per-app tweak crash-loop
//  tracking, and one-shot Safe-Mode launches without tweaks.
//

import Foundation
import KlyxShared

enum ContainerError: LocalizedError {
    case guestNotFound(String)
    case importFailed(String)

    var errorDescription: String? {
        switch self {
        case .guestNotFound(let id):
            return "No guest app matches \(id). It may have been removed since this list was built."
        case .importFailed(let reason):
            return "Could not copy that IPA into the inbox: \(reason)"
        }
    }
}

@MainActor
final class ContainerRuntimeService: ContainerRuntimePort {

    private let safeMode: SafeModeGuard
    private let crashGuard: TweakCrashGuardPort
    private let inbox: URL
    private let keptOriginals: KeptOriginalsStore?
    private(set) var lastStopNote: String?

    init(safeMode: SafeModeGuard,
         crashGuard: TweakCrashGuardPort = TweakCrashGuardService.shared,
         inbox: URL = KlyxPaths.stagedIPAs,
         keptOriginals: KeptOriginalsStore? = nil) {
        self.safeMode = safeMode
        self.crashGuard = crashGuard
        self.inbox = inbox
        self.keptOriginals = keptOriginals
    }

    // MARK: - Guests & Launch

    func guests() -> [GuestAppSummary] {
        let store = GuestRuntimeStore.shared
        if store.allApps.isEmpty {
            store.reloadFromDisk()
        }
        let running = UserDefaults.standard.string(forKey: "selected")
        return store.allApps.map { info in
            summary(for: info, runningIdentifier: running)
        }
    }

    func launch(_ id: String) async throws {
        try await performLaunch(id, forceBypassTweaks: false)
    }

    func launchWithoutTweaks(_ id: String) async throws {
        crashGuard.armSafeLaunchWithoutTweaks(for: id)
        try await performLaunch(id, forceBypassTweaks: true)
    }

    private func performLaunch(_ id: String, forceBypassTweaks: Bool) async throws {
        let store = GuestRuntimeStore.shared
        guard let target = findGuest(id: id, in: store) else {
            throw ContainerError.guestNotFound(id)
        }

        let bypassRequested = forceBypassTweaks || crashGuard.consumeSafeLaunchBypass(for: id)
        let priorLoad = target.dontLoadTweakLoader
        let priorInject = target.dontInjectTweakLoader

        if bypassRequested {
            target.dontLoadTweakLoader = true
            target.dontInjectTweakLoader = true
            target.save()
        }
        defer {
            if bypassRequested {
                target.dontLoadTweakLoader = priorLoad
                target.dontInjectTweakLoader = priorInject
                target.save()
            }
        }

        let guestName = target.displayName() ?? id
        let bundleID = target.bundleIdentifier() ?? id
        let willInjectTweaks = !bypassRequested
            && !target.dontLoadTweakLoader
            && !target.dontInjectTweakLoader
            && !configuredTweakNames(for: target).isEmpty

        let startedAt = Date()
        safeMode.noteLaunch(bundleID: bundleID, guestName: guestName)
        crashGuard.noteLaunchStarted(
            appIdentifier: id,
            bundleID: bundleID,
            displayName: guestName,
            hasInjectedTweaks: willInjectTweaks,
            at: startedAt
        )

        do {
            try await store.launchApp(target, bypassTweaks: bypassRequested)
            safeMode.noteHealthy(bundleID: bundleID)
            if willInjectTweaks, Date().timeIntervalSince(startedAt) >= TweakCrashGuardRecord.rapidCrashWindowSeconds {
                crashGuard.noteLaunchSurvivedThreshold(appIdentifier: id)
            }
        } catch {
            safeMode.noteHealthy(bundleID: bundleID)
            _ = crashGuard.noteProcessTerminated(appIdentifier: id, at: Date())
            throw error
        }
    }

    func stopAll() {
        UserDefaults.standard.removeObject(forKey: "KlyxPendingGuestTicket")
        UserDefaults.standard.removeObject(forKey: "selected")
        lastStopNote = "Guest apps run in isolated sessions. Close active guests from the app switcher."
    }

    // MARK: - Staging & Import

    func stageIncomingFile(from picked: URL) throws -> URL {
        do {
            return try SecurityScopedInboxCopy.copy(from: picked, into: inbox)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }
    }

    func stageUniqueIncomingFile(from picked: URL) throws -> URL {
        do {
            let stem = picked.deletingPathExtension().lastPathComponent
            let ext = picked.pathExtension
            let suffix = UUID().uuidString
            let uniqueName = ext.isEmpty ? "\(stem)-\(suffix)" : "\(stem)-\(suffix).\(ext)"
            return try SecurityScopedInboxCopy.copy(
                from: picked,
                into: inbox,
                destinationFileName: uniqueName
            )
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }
    }

    func discardStagedIPA(_ url: URL) {
        let stagedRoot = inbox.standardizedFileURL.path
        let stagedPath = url.standardizedFileURL.path
        guard url.isFileURL,
              stagedPath.hasPrefix(stagedRoot + "/"),
              ["ipa", "tipa"].contains(url.pathExtension.lowercased()) else { return }

        let downloadRoot = KlyxPaths.downloadedIPAs.standardizedFileURL.path
        let isContentAddressedDownload = stagedPath == downloadRoot
            || stagedPath.hasPrefix(downloadRoot + "/")
        guard !isContentAddressedDownload else { return }
        discardStagedFile(url)
    }

    func discardStagedFile(_ url: URL) {
        let stagedRoot = inbox.standardizedFileURL.path
        let stagedPath = url.standardizedFileURL.path
        guard url.isFileURL, stagedPath.hasPrefix(stagedRoot + "/") else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func importIPA(from picked: URL) async throws -> URL {
        do {
            return try await SecurityScopedInboxCopy.copyAsync(from: picked, into: inbox)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }
    }

    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary {
        let work = KlyxPaths.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let tree = work.appendingPathComponent("guest", isDirectory: true)

        let (appBundle, report) = try await Task.detached(priority: .userInitiated) {
            _ = try ArchiveSnapshot.extract(input.url, into: tree, expected: input.sha256)
            let app = try SmartInstallRouter.rootApp(in: tree)
            let preflight = try IPAPreflightService.inspectAppBundle(app, packageSizeBytes: 0, selection: nil)
            if preflight.encryption.isEncrypted {
                throw SigningRecoveryError.encryptedBinary(
                    executableName: preflight.encryption.executableName,
                    cryptIDs: preflight.encryption.cryptIDs
                )
            }
            return (app, preflight)
        }.value
        try Task.checkCancellation()
        let registered = try registerGuestBundle(appBundle)

        let cached = keptOriginals?.storeOriginalIfEnabled(
            from: input.url,
            bundleID: registered.bundleID,
            displayName: registered.displayName,
            version: report.version
        )
        let shaHex = cached?.sha256Hex ?? KeptOriginalsStore.hexString(from: input.sha256)
        let recipe = SavedAppSigningRecipe(
            appID: "guest:\(registered.id)",
            originalSHA256Hex: shaHex,
            originalBundleID: registered.bundleID,
            effectiveBundleID: registered.bundleID,
            displayName: registered.displayName,
            overrides: .none,
            injectedTweaks: [],
            targetMode: .guestContainer,
            requireTunnel: false,
            guestRelativePath: registered.id,
            updatedAt: Date()
        )
        keptOriginals?.saveRecipe(recipe)
        return registered
    }

    func upgradeGuestInPlace(guestIdentifier: String,
                             from input: ReviewedIPA,
                             overrides: SigningOverrides) async throws -> GuestAppSummary {
        let store = GuestRuntimeStore.shared
        if store.allApps.isEmpty {
            store.reloadFromDisk()
        }
        guard let existing = store.allApps.first(where: {
            $0.relativeBundlePath == guestIdentifier
                || $0.bundleIdentifier() == guestIdentifier
                || ("guest:" + $0.relativeBundlePath) == guestIdentifier
        }) else {
            throw ContainerError.guestNotFound(guestIdentifier)
        }

        let work = KlyxPaths.work.appendingPathComponent("guest-refresh-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let preparedApp = try await Task.detached(priority: .userInitiated) {
            let copy = try WorkingCopyStripper.prepareWorkingCopy(
                from: input.url,
                into: work,
                overrides: overrides,
                expectedSHA256: input.sha256
            )
            let preflight = try IPAPreflightService.inspectAppBundle(
                copy.appBundle,
                packageSizeBytes: 0,
                selection: nil
            )
            if preflight.encryption.isEncrypted {
                throw SigningRecoveryError.encryptedBinary(
                    executableName: preflight.encryption.executableName,
                    cryptIDs: preflight.encryption.cryptIDs
                )
            }
            return copy.appBundle
        }.value

        return try commitUpgradedBundle(preparedApp, replacing: existing, in: work, store: store)
    }

    // MARK: - Tweaks

    func setTweaksEnabled(_ enabled: Bool, for guest: String) {
        let store = GuestRuntimeStore.shared
        guard let target = findGuest(id: guest, in: store) else { return }
        target.dontLoadTweakLoader = !enabled
        target.dontInjectTweakLoader = !enabled
        target.save()
        if enabled {
            crashGuard.clearCrashLoop(for: guest)
        }
    }

    func setIndividualTweakEnabled(_ enabled: Bool, tweakName: String, for guest: String) {
        let store = GuestRuntimeStore.shared
        guard let target = findGuest(id: guest, in: store),
              let folder = target.tweakFolder, !folder.isEmpty else { return }
        let root = target.isShared ? GuestContainerPaths.sharedTweakPath : GuestContainerPaths.tweakPath
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        let fm = FileManager.default

        let cleanName = tweakName.hasSuffix(".disabled")
            ? String(tweakName.dropLast(".disabled".count))
            : tweakName
        let activeURL = dir.appendingPathComponent(cleanName)
        let disabledURL = dir.appendingPathComponent(cleanName + ".disabled")

        if enabled {
            if fm.fileExists(atPath: disabledURL.path), !fm.fileExists(atPath: activeURL.path) {
                try? fm.moveItem(at: disabledURL, to: activeURL)
            }
        } else {
            if fm.fileExists(atPath: activeURL.path), !fm.fileExists(atPath: disabledURL.path) {
                try? fm.moveItem(at: activeURL, to: disabledURL)
            }
        }
    }
}

// MARK: - Registration & Summary Helpers

private extension ContainerRuntimeService {

    func registerGuestBundle(_ appBundle: URL) throws -> GuestAppSummary {
        let fm = FileManager.default
        let appsDir = GuestContainerPaths.bundlePath
        try fm.createDirectory(at: appsDir, withIntermediateDirectories: true)
        let dest = uniqueDestination(for: appBundle.lastPathComponent, in: appsDir)
        do {
            try fm.moveItem(at: appBundle, to: dest)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }

        guard let info = GuestAppInfo(bundlePath: dest.path, isShared: false),
              let bundleID = info.bundleIdentifier(), !bundleID.isEmpty else {
            try? fm.removeItem(at: dest)
            throw ContainerError.importFailed("The copied app has no readable bundle identifier.")
        }

        patchGuestExecutableIfPresent(in: info, bundleURL: dest)
        if info.dataUUID == nil || info.dataUUID?.isEmpty == true {
            info.dataUUID = UUID().uuidString
        }
        info.save()
        GuestRuntimeStore.shared.reloadFromDisk()
        return summary(for: info, runningIdentifier: UserDefaults.standard.string(forKey: "selected"))
    }

    func commitUpgradedBundle(_ preparedApp: URL,
                              replacing existing: GuestAppInfo,
                              in work: URL,
                              store: GuestRuntimeStore) throws -> GuestAppSummary {
        let fm = FileManager.default
        let destination = existing.bundleURL
        let savedMetaURL = destination.appendingPathComponent("KlyxGuestInfo.plist")
        let savedMetaData = try? Data(contentsOf: savedMetaURL)

        let backupURL = work.appendingPathComponent("previous-guest.app", isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.moveItem(at: destination, to: backupURL)
        }
        do {
            try fm.moveItem(at: preparedApp, to: destination)
            if let savedMetaData {
                try savedMetaData.write(to: savedMetaURL, options: .atomic)
            }
            guard let refreshed = GuestAppInfo(bundlePath: destination.path, isShared: existing.isShared) else {
                throw ContainerError.importFailed("The refreshed guest bundle could not be read.")
            }
            patchGuestExecutableIfPresent(in: refreshed, bundleURL: destination)
            refreshed.save()
            store.reloadFromDisk()
            return summary(for: refreshed, runningIdentifier: UserDefaults.standard.string(forKey: "selected"))
        } catch {
            try? fm.removeItem(at: destination)
            if fm.fileExists(atPath: backupURL.path) {
                try? fm.moveItem(at: backupURL, to: destination)
            }
            throw error
        }
    }

    func patchGuestExecutableIfPresent(in info: GuestAppInfo, bundleURL: URL) {
        guard let execName = info.executableName(), !execName.isEmpty else { return }
        let execPath = bundleURL.appendingPathComponent(execName).path
        _ = execPath.withCString { klyx_macho_patch_file_to_dylib($0) }
    }

    func uniqueDestination(for appFolderName: String, in directory: URL) -> URL {
        let fm = FileManager.default
        let candidate = directory.appendingPathComponent(appFolderName, isDirectory: true)
        if !fm.fileExists(atPath: candidate.path) { return candidate }
        let stem = URL(fileURLWithPath: appFolderName).deletingPathExtension().lastPathComponent
        for index in 2...999 {
            let next = directory.appendingPathComponent("\(stem)-\(index).app", isDirectory: true)
            if !fm.fileExists(atPath: next.path) { return next }
        }
        return directory.appendingPathComponent("\(stem)-\(UUID().uuidString.prefix(6)).app", isDirectory: true)
    }

    func findGuest(id: String, in store: GuestRuntimeStore) -> GuestAppInfo? {
        if store.allApps.isEmpty {
            store.reloadFromDisk()
        }
        return store.allApps.first {
            $0.relativeBundlePath == id || $0.bundleIdentifier() == id
        }
    }

    func summary(for info: GuestAppInfo, runningIdentifier: String?) -> GuestAppSummary {
        let rel = info.relativeBundlePath
        let bundleID = info.bundleIdentifier() ?? ""
        let identifier = !rel.isEmpty ? rel : bundleID
        let crashRecord = crashGuard.record(for: identifier) ?? crashGuard.record(for: bundleID)
        return GuestAppSummary(
            id: identifier,
            bundleID: bundleID,
            displayName: info.displayName() ?? bundleID,
            version: info.version() ?? "",
            isRunning: runningIdentifier == rel || runningIdentifier == bundleID,
            tweaksEnabled: !info.dontLoadTweakLoader && !info.dontInjectTweakLoader,
            configuredTweaks: configuredTweakNames(for: info),
            tweakSafeModeEnabled: crashRecord?.tweakSafeModeEnabled ?? false,
            consecutiveRapidCrashCount: crashRecord?.consecutiveRapidCrashCount ?? 0
        )
    }

    func configuredTweakNames(for info: GuestAppInfo) -> [String] {
        guard let folder = info.tweakFolder, !folder.isEmpty else { return [] }
        let root = info.isShared ? GuestContainerPaths.sharedTweakPath : GuestContainerPaths.tweakPath
        let dir = root.appendingPathComponent(folder, isDirectory: true)
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .map(\.lastPathComponent)
            .filter { name in
                let lower = name.lowercased()
                return lower.hasSuffix(".dylib")
                    || lower.hasSuffix(".deb")
                    || lower.hasSuffix(".dylib.disabled")
                    || lower.hasSuffix(".deb.disabled")
            }
            .sorted()
    }
}
