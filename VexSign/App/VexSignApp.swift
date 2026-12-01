//
//  VexSignApp.swift
//  VexSign
//
//  Single `@main` entry point for VexSign.
//  Checks `GuestLaunchGate.dispatch()` prior to SwiftUI initialization so a pending
//  guest launch transfers control to `Core/VexGuestRuntime` before host UI creation.
//

import BackgroundTasks
import VexDesignSystem
import VexShared
import SwiftUI
import UIKit

@main
enum VexSignEntry {
    static func main() {
        GuestLaunchGate.dispatch()
        VexSignApp.main()
    }
}

struct VexSignApp: App {
    @UIApplicationDelegateAdaptor(VexAppDelegate.self) private var appDelegate

    @StateObject private var deps = DependencyContainer.shared
    @StateObject private var workspace = VexWorkspace.shared
    @StateObject private var signerState = AppState.shared
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var guestRuntime = GuestRuntimeStore.shared

    var body: some Scene {
        WindowGroup {
            VexRootView()
                .environmentObject(deps)
                .environmentObject(workspace)
                .environmentObject(signerState)
                .environmentObject(guestRuntime)
                .environmentObject(localization)
                .environment(\.locale, localization.locale)
                .onOpenURL { url in
                    VexDeepLink.handle(url,
                                        workspace: workspace,
                                        state: signerState,
                                        deps: deps)
                }
        }
    }
}

// MARK: - App delegate

final class VexAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        VexBootstrap.bootstrap()
        SafeModeGuard.shared.evaluateAtStartup(
            autoGuard: DependencyContainer.shared.signingRules.rules.safeModeGuard
        )
        TweakCrashGuardService.shared.reconcilePendingLaunchAtStartup()
        DependencyContainer.shared.start()
        return true
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        DependencyContainer.shared.transport.stop()
        BackgroundRenewalService.shared.schedule()
    }

    func application(_ app: UIApplication,
                     open url: URL,
                     options: [UIApplication.OpenURLOptionsKey: Any] = [:]) -> Bool {
        VexDeepLink.handle(url,
                            workspace: VexWorkspace.shared,
                            state: AppState.shared,
                            deps: DependencyContainer.shared)
        return true
    }
}

// MARK: - Bootstrap

enum VexBootstrap {
    private static var didRun = false

    @MainActor
    static func bootstrap() {
        guard !didRun else { return }
        didRun = true
        GuestContainerPaths.ensureDirectoriesExist()
        GuestRuntimeStore.shared.reloadFromDisk()
        CertificateSyncService.shared.observe(AppState.shared)
    }
}
