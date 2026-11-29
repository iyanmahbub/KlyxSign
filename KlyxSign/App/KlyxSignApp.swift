//
//  KlyxSignApp.swift
//  KlyxSign
//
//  The single @main entry point.
//
//  Two vendored @main declarations exist and are both EXCLUDED from this target by
//  project.yml (verified by grep over Engines/):
//    * Engines/KlyxSandbox/LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift
//    * Engines/KlyxSandbox/LaunchAppExtension/LaunchAppExtension.swift
//  plus KlyxSignerUI/Sources/SayoSignApp.swift, which defines no @main of its own but
//  declares the conflicting `extension UTType` (see KlyxSign/App/Compat.swift).
//
//  LiveContainer's initialisation is preserved rather than re-invented: its @main body
//  scanned LCPath.bundlePath / lcGroupBundlePath and populated DataManager.shared.model.
//  That work now happens in KlyxBootstrap.bootstrap() before the UI appears, so the
//  vendored Containers view has the state it expects.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI
import UIKit

/// The process entry point. `@main` lands here rather than on `KlyxSignApp`
/// because a pending guest launch must be dispatched BEFORE SwiftUI/UIKit starts
/// (the same position upstream's LiveContainer/main.c held): `KlyxSignApp.main()`
/// only runs once the guest path has had its chance. See GuestLaunchGate.
@main
enum KlyxSignEntry {
    static func main() {
        GuestLaunchGate.dispatch()
        KlyxSignApp.main()
    }
}

struct KlyxSignApp: App {
    @UIApplicationDelegateAdaptor(KlyxAppDelegate.self) private var appDelegate

    /// Composition root: the only owner of the concrete adapters. Every feature reads
    /// the ports off this object, never the adapters themselves.
    @StateObject private var deps = DependencyContainer.shared
    @StateObject private var workspace = KlyxWorkspace.shared
    @StateObject private var state = AppState.shared
    @StateObject private var certImport = CertificateImportCoordinator.shared
    @ObservedObject private var localization = LocalizationManager.shared
    @Environment(\.colorScheme) private var systemColorScheme
    /// Held by the App struct, not created inside `body`: an inline
    /// `.environmentObject(DownloadHelper())` would hand every view a fresh,
    /// empty instance on each re-evaluation.
    @StateObject private var downloadHelper = DownloadHelper()

    var body: some Scene {
        WindowGroup {
            let appearance = deps.appearance.settings
            let palette = KlyxThemeStyle.palette(
                for: appearance.theme,
                accent: appearance.accent,
                systemColorScheme: systemColorScheme
            )
            KlyxRootView()
                .environmentObject(deps)
                .environmentObject(workspace)
                .environmentObject(state)
                .environmentObject(certImport)
                .environmentObject(DataManager.shared.model)
                .environmentObject(LCAppSortManager.shared)
                // Stand-in for the SceneDelegate that KlyxSandbox's modifiers expect;
                // see KlyxSceneBridge.swift for why upstream never injects one.
                .environmentObject(KlyxSceneBridge.delegate)
                .environmentObject(downloadHelper)
                .environment(\.locale, localization.locale)
                .environment(\.layoutDirection, localization.layoutDirection)
                .tint(palette.accent)
                .background(palette.background.ignoresSafeArea())
                .preferredColorScheme(KlyxThemeStyle.preferredColorScheme(for: appearance.theme))
                .onOpenURL { url in
                    KlyxDeepLink.handle(url,
                                        workspace: workspace,
                                        state: state,
                                        deps: DependencyContainer.shared)
                }
        }
    }

}

// MARK: - App delegate

/// Owns the things that must be wired before the first frame: background task
/// registration, the transfer listener, and the KlyxSandbox bootstrap.
final class KlyxAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        KlyxBootstrap.bootstrap()
        // Escalate to Safe Mode if the previous launch never reported healthy, before
        // the first container screen is built, and reconcile rapid tweak crash-loop records.
        SafeModeGuard.shared.evaluateAtStartup()
        TweakCrashGuardService.shared.reconcilePendingLaunchAtStartup()
        DependencyContainer.shared.start()
        return true
    }

    func application(_ application: UIApplication,
                     configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        // LiveContainer's AppDelegate returns a configuration with SceneDelegate.self.
        // We do the same so `sceneDelegate.window` exists in the UIKit world too, then
        // mirror the window into the SwiftUI placeholder via KlyxSceneBridge.
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        KlyxSceneBridge.adoptKeyWindow()
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        DependencyContainer.shared.transport.stop()
        // Re-arm the refresh request; iOS coalesces these. `DependencyContainer.start()`
        // cannot do this again: it early-returns on `guard !didStart`, which used to
        // leave the BGAppRefreshTask chain dead after the first background entry.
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

/// Reproduces the state loading that LiveContainer's @main init() performed.
/// Kept in one place so it is obvious what was carried over.
enum KlyxBootstrap {
    private static var didRun = false

    static func bootstrap() {
        guard !didRun else { return }
        didRun = true
        loadContainerApps()
        loadDataAndTweakFolders()
        // Mirror whatever certificate KlyxSignerUI already has into the engines.
        Task { @MainActor in
            CertificateSyncService.shared.observe(AppState.shared)
        }
    }

    /// From LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift (init()).
    /// The directory walk itself lives in GuestStore, which also fills in
    /// `relativeBundlePath` and skips directories that are not valid guests.
    private static func loadContainerApps() {
        var apps: [LCAppModel] = []
        var arm32: [LCAppModel] = []
        var hidden: [LCAppModel] = []
        var schemes: Set<String>? = DataManager.shared.model.multiLCStatus != 2 ? Set() : nil

        do {
            try FileManager.default.createDirectory(at: LCPath.bundlePath,
                                                    withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: LCPath.lcGroupBundlePath,
                                                    withIntermediateDirectories: true)
        } catch {
            NSLog("[KlyxSign] could not create container directories: %@",
                  error.localizedDescription)
        }

        for info in GuestStore.allGuests() {
            let model = LCAppModel(appInfo: info)
            if info.isHidden {
                hidden.append(model)
            } else {
                apps.append(model)
                // `urlSchemes` is an untyped NSArray in the ObjC surface, so the
                // bridge hands back [Any]; only the strings join the union.
                schemes?.formUnion(info.urlSchemes().compactMap { $0 as? String })
            }
            if info.is32bitEmulator {
                arm32.append(model)
            }
        }

        DataManager.shared.model.apps = apps
        DataManager.shared.model.arm32EmuApps = arm32
        DataManager.shared.model.hiddenApps = hidden
        if let schemes {
            UserDefaults.lcShared().set(Array(schemes), forKey: "LCGuestURLSchemes")
        }
    }

    /// From LiveContainerSwiftUIApp.initMiscellaneous().
    ///
    /// NOTE: this lives on `UserDefaults.lcShared()`, the Swift name of the vendored
    /// `+lcSharedDefaults` (the importer elides the class-name suffix). Declared in an *extension*
    /// in LiveContainerSwiftUI/Utilities/Shared.swift. Swift extensions need no import
    /// inside one module, so this resolves — but it is a dependency on vendored code that
    /// would break silently if that file were ever excluded.
    private static func loadDataAndTweakFolders() {
        let fm = FileManager()
        var dataFolders: [String] = []
        var tweakFolders: [String] = []

        do {
            try fm.createDirectory(at: LCPath.dataPath, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: LCPath.dataPath.path)) ?? []
                where LCPath.dataPath.appendingPathComponent(name).hasDirectoryPath {
                dataFolders.append(name)
            }

            try fm.createDirectory(at: LCPath.tweakPath, withIntermediateDirectories: true)
            for name in (try? fm.contentsOfDirectory(atPath: LCPath.tweakPath.path)) ?? []
                where LCPath.tweakPath.appendingPathComponent(name).hasDirectoryPath {
                tweakFolders.append(name.hasSuffix(".disabled") ? String(name.dropLast(".disabled".count)) : name)
            }
        } catch {
            NSLog("[KlyxSign] folder scan failed: %@", error.localizedDescription)
        }

        DataManager.shared.model.appDataFolderNames = dataFolders
        DataManager.shared.model.tweakFolderNames = tweakFolders
    }
}
