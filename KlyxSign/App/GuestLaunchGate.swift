//
//  GuestLaunchGate.swift
//  KlyxSign
//
//  Process-entry gate invoked before `KlyxSignApp.main()`.
//  When a guest launch ticket is pending in host standard defaults, `KlyxGuestRuntimeMain`
//  installs sandbox hooks, loads enabled tweaks, `dlopen`s the guest Mach-O, and transfers
//  execution to the guest's `main(argc, argv)`. Otherwise it returns 0 immediately so the
//  host SwiftUI app launches normally.
//

import Foundation

enum GuestLaunchGate {
    /// Hands control to the guest runtime when a launch ticket is pending; no-op otherwise.
    static func dispatch() {
        _ = KlyxGuestRuntimeMain(CommandLine.argc, CommandLine.unsafeArgv)
    }
}
