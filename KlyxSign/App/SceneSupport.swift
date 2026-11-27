//
//  SceneSupport.swift
//  KlyxSign
//
//  Carries over the one piece of
//  Engines/KlyxSandbox/LiveContainerSwiftUI/App/AppDelegate.swift that other vendored
//  code depends on. That file mixes four things, and only the app-delegate half must go:
//
//    @objc class AppDelegate            -> replaced by KlyxAppDelegate (KlyxSignApp.swift)
//    class SceneDelegate                -> KEPT, here
//    @objc extension UIApplication      -> DROPPED, see below
//    public class ViewAppIntentHandler  -> dropped: needs an Intents extension, and with
//                                          AppDelegate gone there is no `handlerFor intent:`
//
//  WHY THE UIApplication EXTENSION IS DROPPED (not an oversight)
//  -----------------------------------------------------------
//  Upstream's AppDelegate does:
//
//      method_exchangeImplementations(
//          class_getInstanceMethod(UIApplication.self, #selector(requestSceneSessionActivation(_:userActivity:options:errorHandler:))),
//          class_getInstanceMethod(UIApplication.self, #selector(hook_requestSceneSessionActivation(_:userActivity:options:errorHandler:))))
//
//  `hook_requestSceneSessionActivation` calls itself under that name; it only terminates
//  because the exchange swapped the implementations. Copying the extension *without* the
//  exchange — which is what happens once AppDelegate is excluded — makes it call itself
//  forever and crash the app on the first scene activation.
//
//  The hook exists to force fullscreen for LiveContainer's multitask windows
//  (MultitaskDockView/MultitaskAppWindow). KlyxSign embeds LCAppListView, not the
//  multitask dock, so the hook has no consumer here. If multitasking is wired up later,
//  restore the extension *together with* the exchange call and the
//  `_setRequestFullscreen` private API.
//

import SwiftUI
import UIKit

/// Required by KlyxSandbox's `DocModifier` and `TextFieldAlertModifier`, which declare
/// `@EnvironmentObject var sceneDelegate: SceneDelegate`. Also referenced by
/// LCTabView and MultitaskAppWindow (not embedded, but compiled).
final class SceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        // Same line as upstream: adopts the scene's key window once it exists.
        self.window = (scene as? UIWindowScene)?.keyWindow
    }
}
