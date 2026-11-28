//
//  GuestLaunchGate.swift
//  KlyxSign/App
//
//  The process-level guest dispatch that LiveContainer/main.c used to own.
//
//  HOW A GUEST LAUNCH WORKS
//  ------------------------
//  `LCAppModel.runApp` writes "selected" / "selectedContainer" to standard
//  defaults and calls `LCSharedUtils.launchToGuestAppWithClassicMode:`, which
//  opens this app's own bundle id again and SIGKILLs the current process. The
//  relaunched process is supposed to dispatch into `LiveContainerMain` BEFORE
//  any UI starts: it reads the "selected" record and runs the guest binary
//  in-process (invokeAppMain), only returning when the guest exits.
//
//  Upstream, that dispatch IS the process main() (LiveContainer/main.c loads
//  LiveContainerShared and tails into LiveContainerMain). KlyxSign excludes
//  main.c because it would be a second main(), so the same sequence runs here,
//  at the very top of the host's main(), before `KlyxSignApp.main()` brings up
//  SwiftUI. Without this gate a guest relaunch just reopened the host UI and
//  the guest never started.
//
//  The tail of LiveContainerMain() would dlopen LiveContainerSwiftUI.framework
//  and call its main; in this monolithic target the UI is linked into the main
//  binary, and Tools/klyx-engine-patches.py makes that tail return instead, so
//  control comes back here and the host UI starts (the same shape as upstream:
//  guest runs first, UI after).
//

import Darwin
import Foundation

enum GuestLaunchGate {

    /// Runs before any UI exists. Returns only when there is no guest to run,
    /// the guest has exited, or the dispatch failed (which is logged).
    static func dispatch() {
        preloadLibraries()
        let status = LiveContainerMain(_NSGetArgc().pointee, _NSGetArgv().pointee)
        if status != 0 {
            // LiveContainerMain wrote a human-readable reason under "error"
            // (LCBootstrap.m); surface it in the log — the host UI shows it in
            // the vendored settings screen as upstream did.
            let reason = UserDefaults.standard.string(forKey: "error") ?? "unknown reason"
            NSLog("[KlyxSign] LiveContainerMain returned %d: %@", status, reason)
        }
    }

    /// True when a guest launch is recorded and this process should hand over to
    /// the dispatcher. Kept for diagnostics; `dispatch()` itself is unconditional
    /// because LiveContainerMain also performs the engine's process init.
    static var isGuestLaunchPending: Bool {
        guard let selected = UserDefaults.standard.string(forKey: "selected") else { return false }
        return selected != "ui"
    }

    /// Mirrors LiveContainer/main.c: a previous launch can record libraries that
    /// must be dlopen()ed before the guest runs (the iOS 26 MetalANGLE preload,
    /// LCAppModel writes the list).
    private static func preloadLibraries() {
        let file = NSHomeDirectory() + "/Library/preloadLibraries.txt"
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(atPath: file)
        for line in text.split(separator: "\n") {
            let path = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty {
                dlopen(path, RTLD_LAZY | RTLD_GLOBAL)
            }
        }
    }
}
