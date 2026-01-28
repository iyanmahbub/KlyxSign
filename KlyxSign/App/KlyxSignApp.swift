//
//  KlyxSignApp.swift
//  KlyxSign
//
//  Single `@main` entry point for KlyxSign.
//  Checks `GuestLaunchGate.dispatch()` prior to SwiftUI initialization so a pending
//  guest launch transfers control to `Core/KlyxGuestRuntime` before host UI creation.
//

import BackgroundTasks
import KlyxDesignSystem
import KlyxShared
import SwiftUI
import UIKit

@main
enum KlyxSignEntry {
    static func main() {
        GuestLaunchGate.dispatch()
        KlyxSignApp.main()
    }
}

struct KlyxSignApp: App {
    @UIApplicationDelegateAdaptor(KlyxAppDelegate.self) private var appDelegate

    @StateObject private var deps = DependencyContainer.shared
    @StateObject private var workspace = KlyxWorkspace.shared
    @StateObject private var signerState = AppState.shared
    @ObservedObject private var localization = LocalizationManager.shared
    @ObservedObject private var guestRuntime = GuestRuntimeStore.shared

    var body: some Scene {
        WindowGroup {
            KlyxRootView()
                .environmentObject(deps)
                .environmentObject(workspace)
                .environmentObject(signerState)
                .environmentObject(guestRuntime)
                .environmentObject(localization)
                .environment(\.locale, localization.locale)
                .onOpenURL { url in
                    KlyxDeepLink.handle(url,
                                        workspace: workspace,
                                        state: signerState,
                                        deps: deps)
                }
        }
    }
}

// MARK: - App delegate

final class KlyxAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        KlyxBootstrap.bootstrap()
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
        KlyxDeepLink.handle(url,
                            workspace: KlyxWorkspace.shared,
                            state: AppState.shared,
                            deps: DependencyContainer.shared)
        return true
    }
}

// MARK: - Bootstrap

enum KlyxBootstrap {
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
