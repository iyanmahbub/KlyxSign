//
//  GuestLaunchDelegate.swift
//  KlyxSign/Services
//
//  The `LCAppModelDelegate` the host attaches to every guest launch.
//
//  WHY IT IS NEEDED
//  ----------------
//  `LCAppModel.runApp` consults its delegate at the two moments where a launch
//  genuinely needs the UI: the JIT prompt (the guest needs a debugger attached
//  before it starts) and the multitask prompt (the guest is about to open in its
//  own window). With `delegate == nil` the multitask guard aborts the launch
//  silently (`guard let ans = await delegate?.showRunWhenMultitaskAlert(), ans`
//  fails on nil) and JIT never gets requested — the prompts are not "optional
//  polish", they are part of the launch contract.
//
//  This implementation mirrors the vendored `LCAppListView` delegate without its
//  sheet-based UI: an alert for the multitask question, the platform JIT enablers
//  (StikDebug / StosDebug URL schemes and LCUtils.askForJIT) for the JIT paths.
//

import Foundation
import UIKit

final class GuestLaunchDelegate: NSObject, LCAppModelDelegate {

    func closeNavigationView() {
        // The host owns its navigation stack; there is nothing to unwind here.
    }

    func changeAppVisibility(app: LCAppModel) {
        // Visibility is persisted by LCAppInfo.save(); the guest lists read
        // DataManager on next render.
    }

    // MARK: - JIT

    func jitLaunch(appName: String, classicMode: UInt) async {
        await jitLaunch(withScript: "", appName: appName, classicMode: classicMode)
    }

    func jitLaunch(withScript script: String, appName: String, classicMode: UInt) async {
        // The ask drives the configured JIT enabler; when it returns, hand the
        // process to the guest the same way the non-JIT path does.
        _ = await LCUtils.askForJIT(withScript: script, appName: appName, classicMode: classicMode) { _ in }
        LCSharedUtils.launchToGuestApp(withClassicMode: classicMode)
    }

    func jitLaunch(withPID pid: Int, withScript script: String?, appName: String) async {
        // Multitask flow: the guest is already spawned (LiveProcess); the JIT
        // enabler only needs its PID. Same URL shapes LCAppListView builds.
        let encoded = script?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)
            .map { "&script=\($0)" } ?? ""
        let bundleID = Bundle.main.bundleIdentifier ?? "com.klyxsign.app"

        let candidates = [
            "stikjit://enable-jit?bundle-id=\(bundleID)&pid=\(pid)\(encoded)",
            "stosdebug://enableJIT?bundleId=\(bundleID)&appName=\(appName)&pid=\(pid)&relaunchApp=false&forcePID=true\(encoded)",
        ]
        for candidate in candidates {
            guard let url = URL(string: candidate), await UIApplication.shared.canOpenURL(url) else { continue }
            await UIApplication.shared.open(url)
            return
        }
        NSLog("[KlyxSign] JIT: no JIT enabler app is installed (looked for StikDebug/StosDebug)")
    }

    // MARK: - Multitask prompt

    func showRunWhenMultitaskAlert() async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            DispatchQueue.main.async {
                guard let presenter = Self.topViewController() else {
                    // No UI to ask from: refuse rather than silently proceeding
                    // into a window the user did not approve.
                    continuation.resume(returning: false)
                    return
                }
                let alert = UIAlertController(
                    title: "Run in a multitask window?",
                    message: "This app opens in its own window alongside KlyxSign.",
                    preferredStyle: .alert
                )
                alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                    continuation.resume(returning: false)
                })
                alert.addAction(UIAlertAction(title: "Run", style: .default) { _ in
                    continuation.resume(returning: true)
                })
                presenter.present(alert, animated: true)
            }
        }
    }

    private static func topViewController() -> UIViewController? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        let root = windows.first(where: \.isKeyWindow)?.rootViewController
        var top = root
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
