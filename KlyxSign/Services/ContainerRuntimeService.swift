//
//  ContainerRuntimeService.swift
//  KlyxSign
//
//  `ContainerRuntimePort` implementation: the adapter between the feature layer and
//  LiveContainer's guest-execution models, including kept-original caching and
//  in-place guest bundle updates that preserve `LCAppInfo.plist` / container data.
//

import Foundation

@MainActor
final class ContainerRuntimeService: ContainerRuntimePort {

    private let safeMode: SafeModePort
    private let inbox: URL
    private let keptOriginals: KeptOriginalsStore?
    /// The launch delegate `runApp` consults for JIT/multitask prompts.
    private let guestDelegate = GuestLaunchDelegate()
    /// Set by `stopAll()`, surfaced in the UI so the limitation is visible.
    private(set) var lastStopNote: String?

    init(safeMode: SafeModePort,
         inbox: URL = KlyxPaths.inbox,
         keptOriginals: KeptOriginalsStore? = nil) {
        self.safeMode = safeMode
        self.inbox = inbox
        self.keptOriginals = keptOriginals
    }

    // MARK: - Guests

    func guests() -> [GuestAppSummary] {
        let model = DataManager.shared.model
        return model.apps.map { app -> GuestAppSummary in
            let id = app.appInfo.relativeBundlePath ?? app.appInfo.bundleIdentifier() ?? UUID().uuidString
            return GuestAppSummary(
                id: id,
                bundleID: app.appInfo.bundleIdentifier() ?? "",
                displayName: app.appInfo.displayName() ?? id,
                isRunning: app.isAppRunning,
                tweaksEnabled: !(app.appInfo.dontLoadTweakLoader || app.appInfo.dontInjectTweakLoader)
            )
        }
    }

    // MARK: - Launch

    func launch(_ id: String) async throws {
        guard let app = DataManager.shared.model.apps.first(where: {
            $0.appInfo.relativeBundlePath == id || $0.appInfo.bundleIdentifier() == id
        }) else {
            throw ContainerError.guestNotFound(id)
        }

        app.delegate = guestDelegate

        let bundleID = app.appInfo.relativeBundlePath ?? id
        safeMode.noteLaunch(bundleID: bundleID, guestName: app.appInfo.displayName() ?? bundleID)

        try await app.runApp(multitask: nil)

        safeMode.noteHealthy(bundleID: bundleID)
    }

    func stopAll() {
        lastStopNote = "Guest apps run as separate processes and cannot be terminated from "
            + "the host. Close them from the app switcher."
    }

    // MARK: - Import & In-Place Guest Refresh

    func importIPA(from picked: URL) async throws -> URL {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }

        let destination = inbox.appendingPathComponent(UUID().uuidString + "-" + picked.lastPathComponent)
        let fm = FileManager.default
        do {
            try fm.copyItem(at: picked, to: destination)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }
        return destination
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
            return GuestAppSummary(
                id: relativeName,
                bundleID: refreshedInfo.bundleIdentifier() ?? "",
                displayName: refreshedInfo.displayName() ?? relativeName,
                isRunning: false,
                tweaksEnabled: !(refreshedInfo.dontLoadTweakLoader || refreshedInfo.dontInjectTweakLoader)
            )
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
        return GuestAppSummary(
            id: name,
            bundleID: bundleID,
            displayName: info.displayName() ?? name,
            isRunning: false,
            tweaksEnabled: !(info.dontLoadTweakLoader || info.dontInjectTweakLoader)
        )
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
