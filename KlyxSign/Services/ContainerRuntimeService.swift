//
//  ContainerRuntimeService.swift
//  KlyxSign
//
//  `ContainerRuntimePort` implementation: the adapter between the feature layer and
//  LiveContainer's guest-execution models.
//
//  Reads go through `DataManager.shared.model` (the shared state the vendored app-list
//  view also renders). Writes go through `LCAppInfo`, whose -save persists to the
//  guest's LCAppInfo.plist, which LCBootstrap reads at launch.
//

import Foundation

@MainActor
final class ContainerRuntimeService: ContainerRuntimePort {

    private let safeMode: SafeModePort
    private let inbox: URL
    /// The launch delegate `runApp` consults for JIT/multitask prompts. Held here
    /// (a plain delegate protocol, so nothing else keeps it alive).
    private let guestDelegate = GuestLaunchDelegate()
    /// Set by `stopAll()`, surfaced in the UI so the limitation is visible.
    private(set) var lastStopNote: String?

    init(safeMode: SafeModePort, inbox: URL = KlyxPaths.inbox) {
        self.safeMode = safeMode
        self.inbox = inbox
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

        // The delegate answers the JIT and multitask prompts `runApp` raises;
        // with a nil delegate the multitask path aborts silently (LCAppModel
        // guards on the delegate's answer) and JIT is never requested.
        app.delegate = guestDelegate

        let bundleID = app.appInfo.relativeBundlePath ?? id
        // Recorded *before* the hand-off: if the process dies during the hand-off the
        // record stays, and SafeModeGuard escalates on the next start.
        safeMode.noteLaunch(bundleID: bundleID, guestName: app.appInfo.displayName() ?? bundleID)

        try await app.runApp(multitask: nil)

        // The hand-off returned. Whether the guest itself then stays alive is not
        // observable from here; see the note at the top of SafeModeGuard.
        safeMode.noteHealthy(bundleID: bundleID)
    }

    func stopAll() {
        // LiveContainer exposes no "kill every guest": guests are separate processes that
        // KlyxSign hands control to, and a host cannot terminate another app. Reported
        // honestly instead of pretending to stop them.
        lastStopNote = "Guest apps run as separate processes and cannot be terminated from "
            + "the host. Close them from the app switcher."
    }

    // MARK: - Import

    func importIPA(from picked: URL) async throws -> URL {
        // The picked URL is security-scoped; the scope must be closed here so no
        // caller above this layer has to know that.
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

    /// Installs an IPA as a container guest: unpacks to scratch space, copies the
    /// .app under the guest roots and registers it with the shared model, so the
    /// very next `guests()` / `launch(_:)` sees it. This is what "Add to
    /// Containers" promises — no SpringBoard install, no provisioning profile.
    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary {

        let work = KlyxPaths.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let tree = work.appendingPathComponent("guest", isDirectory: true)
        let appBundle = try await Task.detached(priority: .userInitiated) {
            _ = try ArchiveSnapshot.extract(input.url, into: tree, expected: input.sha256)
            let app = try SmartInstallRouter.rootApp(in: tree)
            let preflight = try IPAPreflightService.inspectAppBundle(app, packageSizeBytes: 0, selection: nil)
            if preflight.encryption.isEncrypted {
                throw SigningRecoveryError.encryptedBinary(
                    executableName: preflight.encryption.executableName,
                    cryptIDs: preflight.encryption.cryptIDs
                )
            }
            return app
        }.value
        try Task.checkCancellation()
        return try register(appBundle: appBundle)
    }

    private func register(appBundle: URL) throws -> GuestAppSummary {
        let fm = FileManager.default
        let root = LCPath.bundlePath
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)

        // The guest's directory name is its relative bundle path; keep the .app's
        // own name and only disambiguate on collision.
        var name = appBundle.lastPathComponent
        var destination = root.appendingPathComponent(name)
        var suffix = 2
        while fm.fileExists(atPath: destination.path) {
            name = appBundle.deletingPathExtension().lastPathComponent + "-\(suffix).app"
            destination = root.appendingPathComponent(name)
            suffix += 1
        }
        do {
            // Both locations are in the app sandbox. Publish a complete tree when
            // the guest root is on the same volume, without an observable half-copy.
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
