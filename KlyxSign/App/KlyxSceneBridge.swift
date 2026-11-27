//
//  KlyxSceneBridge.swift
//  KlyxSign
//
//  Bridges UIKit's scene lifecycle to the `SceneDelegate` environment object that
//  KlyxSandbox's modifiers require.
//
//  THE PROBLEM
//  -----------
//  Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/ViewExtensions.swift declares
//      public struct DocModifier: ViewModifier { @EnvironmentObject var sceneDelegate: SceneDelegate … }
//      public struct TextFieldAlertModifier: ViewModifier { @EnvironmentObject var sceneDelegate: SceneDelegate … }
//  and MultitaskAppWindow/LCTabView do the same. A SwiftUI @EnvironmentObject that is
//  never injected crashes when the modifier's body runs.
//
//  Upstream never injects one: grep over Engines/KlyxSandbox finds environmentObject() only
//  for DataManager/LCAppSortManager/DownloadHelper. UIKit creates the real SceneDelegate from
//  `configuration.delegateClass` (LiveContainer's AppDelegate), and SwiftUI has no handle on
//  that instance. So this file supplies a placeholder instance, and — because DocModifier only
//  uses `sceneDelegate.window?.windowScene` to present a document picker — adopts the live
//  UIWindowScene's key window into it as soon as one exists.
//
//  LIMITATION: this is a stand-in, not UIKit's delegate instance. Anything that depends on
//  scene callbacks firing on *this* object (multitask window management) will not work. The
//  views KlyxSign actually embeds (LCAppListView, SourcesView, SettingsView, LibraryView) do
//  not use these modifiers for their primary flows; DocModifier is reached only by the
//  document-picker path, which is what the window adoption makes work.
//

import SwiftUI
import UIKit

@MainActor
enum KlyxSceneBridge {
    /// Injected into the SwiftUI environment as the `SceneDelegate` object.
    static let delegate = SceneDelegate()

    /// Points the placeholder at the live scene's key window.
    static func adoptKeyWindow() {
        guard delegate.window == nil else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            if let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first {
                delegate.window = window
                return
            }
        }
    }
}
