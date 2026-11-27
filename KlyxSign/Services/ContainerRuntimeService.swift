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

        let destination = inbox.appendingPathComponent(picked.lastPathComponent)
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        do {
            try fm.copyItem(at: picked, to: destination)
        } catch {
            throw ContainerError.importFailed(error.localizedDescription)
        }
        return destination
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
