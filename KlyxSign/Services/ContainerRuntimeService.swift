//
//  ContainerRuntimeService.swift
//  KlyxSign
//
//  `ContainerRuntimePort` implementation: the adapter between the feature layer and
//  LiveContainer's guest-execution models, including kept-original caching,
//  in-place guest bundle updates, per-app tweak crash-loop tracking, and one-shot
//  Safe-Mode launches without tweaks.
//

import Foundation
import KlyxShared

@MainActor
final class ContainerRuntimeService: ContainerRuntimePort {

    private let safeMode: SafeModePort
    private let crashGuard: TweakCrashGuardPort
    private let inbox: URL
    private let keptOriginals: KeptOriginalsStore?
    /// The launch delegate `runApp` consults for JIT/multitask prompts.
    private let guestDelegate = GuestLaunchDelegate()
    /// Set by `stopAll()`, surfaced in the UI so the limitation is visible.
    private(set) var lastStopNote: String?

    init(safeMode: SafeModePort,
         crashGuard: TweakCrashGuardPort = TweakCrashGuardService.shared,
         inbox: URL = KlyxPaths.stagedIPAs,
         keptOriginals: KeptOriginalsStore? = nil) {
        self.safeMode = safeMode
        self.crashGuard = crashGuard
        self.inbox = inbox
        self.keptOriginals = keptOriginals
    }

    // MARK: - Guests

    func guests() -> [GuestAppSummary] {
        let model = DataManager.shared.model
        return model.apps.map { app -> GuestAppSummary in
            buildSummary(for: app.appInfo, isRunning: app.isAppRunning)
        }
    }

    private func buildSummary(for info: LCAppInfo, isRunning: Bool) -> GuestAppSummary {
        let id = info.relativeBundlePath ?? info.bundleIdentifier() ?? UUID().uuidString
        let bundleID = info.bundleIdentifier() ?? ""
        let displayName = info.displayName() ?? id
        let version = info.version() ?? ""
        let tweaksEnabled = !(info.dontLoadTweakLoader || info.dontInjectTweakLoader)
        let configuredTweaks = Self.discoverConfiguredTweaks(for: info)
        let guardRecord = crashGuard.record(for: id) ?? crashGuard.record(for: bundleID)
        return GuestAppSummary(
            id: id,
            bundleID: bundleID,
            displayName: displayName,
            version: version,
            isRunning: isRunning,
            tweaksEnabled: tweaksEnabled,
            configuredTweaks: configuredTweaks,
            tweakSafeModeEnabled: guardRecord?.tweakSafeModeEnabled ?? false,
            consecutiveRapidCrashCount: guardRecord?.consecutiveRapidCrashCount ?? 0
        )
    }

    // MARK: - Launch & Safe-Mode One-Shot Launch

    func launch(_ id: String) async throws {
        try await executeLaunch(id: id, forceSkipTweaksOnce: false)
    }

    func launchWithoutTweaks(_ id: String) async throws {
        crashGuard.armSafeLaunchWithoutTweaks(for: id)
        try await executeLaunch(id: id, forceSkipTweaksOnce: true)
    }

    private func executeLaunch(id: String, forceSkipTweaksOnce: Bool) async throws {
        guard let app = DataManager.shared.model.apps.first(where: {
            $0.appInfo.relativeBundlePath == id || $0.appInfo.bundleIdentifier() == id
        }) else {
            throw ContainerError.guestNotFound(id)
        }

        app.delegate = guestDelegate

        let appKey = app.appInfo.relativeBundlePath ?? id
        let bundleID = app.appInfo.bundleIdentifier() ?? appKey
        let displayName = app.appInfo.displayName() ?? appKey
        let shouldBypassOnce = forceSkipTweaksOnce || crashGuard.consumeSafeLaunchBypass(for: appKey)

        let savedDontLoad = app.appInfo.dontLoadTweakLoader
        let savedDontInject = app.appInfo.dontInjectTweakLoader

        if shouldBypassOnce {
            app.appInfo.dontLoadTweakLoader = true
            app.appInfo.dontInjectTweakLoader = true
            app.appInfo.save()
        }

        let tweaksArmedThisLaunch = !(app.appInfo.dontLoadTweakLoader || app.appInfo.dontInjectTweakLoader)
            && Self.hasActiveTweaks(for: app.appInfo)

        let startedAt = Date()
        safeMode.noteLaunch(bundleID: appKey, guestName: displayName)
        crashGuard.noteLaunchStarted(
            appIdentifier: appKey,
            bundleID: bundleID,
            displayName: displayName,
            hasInjectedTweaks: tweaksArmedThisLaunch,
            at: startedAt
        )

        defer {
            if shouldBypassOnce {
                app.appInfo.dontLoadTweakLoader = savedDontLoad
                app.appInfo.dontInjectTweakLoader = savedDontInject
                app.appInfo.save()
            }
        }

        do {
            try await app.runApp(multitask: nil)
            safeMode.noteHealthy(bundleID: appKey)
            if tweaksArmedThisLaunch {
                let elapsed = Date().timeIntervalSince(startedAt)
                if elapsed >= TweakCrashGuardRecord.rapidCrashWindowSeconds {
                    crashGuard.noteLaunchSurvivedThreshold(appIdentifier: appKey)
                }
            }
        } catch {
            _ = crashGuard.noteProcessTerminated(appIdentifier: appKey, at: Date())
            throw error
        }
    }

    func stopAll() {
        lastStopNote = "Guest apps run as separate processes and cannot be terminated from "
            + "the host. Close them from the app switcher."
    }

    // MARK: - Import & In-Place Guest Refresh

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
            return try SecurityScopedInboxCopy.copy(from: picked,
                                                    into: inbox,
                                                    destinationFileName: uniqueName)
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

    /// Installs an IPA as a container guest and caches its unmodified original IPA
    /// in `keptOriginals/` when enabled.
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
        let summary = try register(appBundle: appBundle)

        let cached = keptOriginals?.storeOriginalIfEnabled(
            from: input.url,
            bundleID: summary.bundleID,
            displayName: summary.displayName,
            version: report.version
        )
        let shaHex = cached?.sha256Hex ?? KeptOriginalsStore.hexString(from: input.sha256)
        let recipe = SavedAppSigningRecipe(
            appID: "guest:\(summary.id)",
            originalSHA256Hex: shaHex,
            originalBundleID: summary.bundleID,
            effectiveBundleID: summary.bundleID,
            displayName: summary.displayName,
            overrides: .none,
            injectedTweaks: [],
            targetMode: .guestContainer,
            requireTunnel: false,
            guestRelativePath: summary.id,
            updatedAt: Date()
        )
        keptOriginals?.saveRecipe(recipe)
        return summary
    }

    /// Updates an existing guest container `.app` bundle in-place from `input` while
    /// preserving `LCAppInfo.plist` (`dataUUID`, container assignments, and tweak flags).
    func upgradeGuestInPlace(guestIdentifier: String,
                             from input: ReviewedIPA,
                             overrides: SigningOverrides) async throws -> GuestAppSummary {
        let model = DataManager.shared.model
        guard let existingIdx = model.apps.firstIndex(where: {
            $0.appInfo.relativeBundlePath == guestIdentifier
                || $0.appInfo.bundleIdentifier() == guestIdentifier
                || ("guest:" + ($0.appInfo.relativeBundlePath ?? "")) == guestIdentifier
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

        let fm = FileManager.default
        let targetModel = model.apps[existingIdx]
        let relativeName = targetModel.appInfo.relativeBundlePath ?? preparedApp.lastPathComponent
        let destination = LCPath.bundlePath.appendingPathComponent(relativeName)
        let savedInfoPlistURL = destination.appendingPathComponent("LCAppInfo.plist")
        let savedInfoData = try? Data(contentsOf: savedInfoPlistURL)

        let backupURL = work.appendingPathComponent("previous-guest.app", isDirectory: true)
        if fm.fileExists(atPath: destination.path) {
            try fm.moveItem(at: destination, to: backupURL)
        }
        do {
            try fm.moveItem(at: preparedApp, to: destination)
            if let savedInfoData {
                try savedInfoData.write(to: savedInfoPlistURL, options: .atomic)
            }
            guard let refreshedInfo = LCAppInfo(bundlePath: destination.path) else {
                throw ContainerError.importFailed("The refreshed guest bundle could not be read.")
            }
            refreshedInfo.relativeBundlePath = relativeName
            refreshedInfo.save()
            model.apps[existingIdx] = LCAppModel(appInfo: refreshedInfo)
            return buildSummary(for: refreshedInfo, isRunning: false)
        } catch {
            try? fm.removeItem(at: destination)
            if fm.fileExists(atPath: backupURL.path) {
                try? fm.moveItem(at: backupURL, to: destination)
            }
            throw error
        }
    }

    private func register(appBundle: URL) throws -> GuestAppSummary {
        let fm = FileManager.default
        let root = LCPath.bundlePath
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        var name = appBundle.lastPathComponent
        var destination = root.appendingPathComponent(name)
        var suffix = 2
        while fm.fileExists(atPath: destination.path) {
            name = appBundle.deletingPathExtension().lastPathComponent + "-\(suffix).app"
            destination = root.appendingPathComponent(name)
            suffix += 1
        }
        do {
            try fm.moveItem(at: appBundle, to: destination)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }

        guard let info = LCAppInfo(bundlePath: destination.path) else {
            try? fm.removeItem(at: destination)
            throw ContainerError.importFailed("The copied app could not be read.")
        }
        info.relativeBundlePath = name
        info.isShared = false
        guard let bundleID = info.bundleIdentifier(), !bundleID.isEmpty else {
            try? fm.removeItem(at: destination)
            throw ContainerError.importFailed("The copied app has no bundle identifier.")
        }
        DataManager.shared.model.apps.append(LCAppModel(appInfo: info))
        return buildSummary(for: info, isRunning: false)
    }

    // MARK: - Tweaks

    func setTweaksEnabled(_ enabled: Bool, for guest: String) {
        let apps = DataManager.shared.model.apps.filter {
            $0.appInfo.relativeBundlePath == guest || $0.appInfo.bundleIdentifier() == guest
        }
        for app in apps {
            app.appInfo.dontLoadTweakLoader = !enabled
            app.appInfo.dontInjectTweakLoader = !enabled
            app.appInfo.save()
        }
        if enabled {
            crashGuard.clearCrashLoop(for: guest)
        }
    }

    func setIndividualTweakEnabled(_ enabled: Bool, tweakName: String, for guest: String) {
        guard let app = DataManager.shared.model.apps.first(where: {
            $0.appInfo.relativeBundlePath == guest || $0.appInfo.bundleIdentifier() == guest
        }), let folderURL = Self.tweakFolderURL(for: app.appInfo) else {
            return
        }
        let fm = FileManager.default
        let baseName = tweakName.hasSuffix(".disabled")
            ? String(tweakName.dropLast(".disabled".count))
            : tweakName
        let enabledURL = folderURL.appendingPathComponent(baseName)
        let disabledURL = folderURL.appendingPathComponent(baseName + ".disabled")
        if enabled {
            if fm.fileExists(atPath: disabledURL.path), !fm.fileExists(atPath: enabledURL.path) {
                try? fm.moveItem(at: disabledURL, to: enabledURL)
            }
        } else {
            if fm.fileExists(atPath: enabledURL.path), !fm.fileExists(atPath: disabledURL.path) {
                try? fm.moveItem(at: enabledURL, to: disabledURL)
            }
        }
    }

    private static func tweakFolderURL(for info: LCAppInfo) -> URL? {
        guard let folderName = info.tweakFolder, !folderName.isEmpty else { return nil }
        let root = info.isShared ? LCPath.lcGroupTweakPath : LCPath.tweakPath
        return root.appendingPathComponent(folderName, isDirectory: true)
    }

    private static func discoverConfiguredTweaks(for info: LCAppInfo) -> [String] {
        let fm = FileManager.default
        var names: [String] = []

        if let folderURL = tweakFolderURL(for: info),
           let items = try? fm.contentsOfDirectory(atPath: folderURL.path) {
            for item in items.sorted() {
                let lower = item.lowercased()
                if lower.hasSuffix(".dylib") || lower.hasSuffix(".deb")
                    || lower.hasSuffix(".dylib.disabled") || lower.hasSuffix(".deb.disabled") {
                    names.append(item)
                }
            }
        }

        if let bundlePath = info.bundlePath() {
            let frameworksDir = URL(fileURLWithPath: bundlePath).appendingPathComponent("Frameworks", isDirectory: true)
            if let fwItems = try? fm.contentsOfDirectory(atPath: frameworksDir.path) {
                for item in fwItems.sorted() where item.lowercased().hasSuffix(".dylib") {
                    if !names.contains(item) {
                        names.append(item)
                    }
                }
            }
        }
        return names
    }

    private static func hasActiveTweaks(for info: LCAppInfo) -> Bool {
        let configured = discoverConfiguredTweaks(for: info)
        if configured.contains(where: { !$0.lowercased().hasSuffix(".disabled") }) {
            return true
        }
        // Global Tweaks folder can also hold active .dylibs loaded by TweakLoader.
        let globalRoot = info.isShared ? LCPath.lcGroupTweakPath : LCPath.tweakPath
        let globalItems = (try? FileManager.default.contentsOfDirectory(atPath: globalRoot.path)) ?? []
        return globalItems.contains { item in
            let lower = item.lowercased()
            return lower != "tweakloader.dylib" && (lower.hasSuffix(".dylib") || lower.hasSuffix(".deb"))
        }
    }
}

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
