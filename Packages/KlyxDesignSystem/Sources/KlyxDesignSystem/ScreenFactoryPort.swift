//
//  ScreenFactoryPort.swift
//  KlyxDesignSystem
//
//  SwiftUI screen-factory seam. Kept in KlyxDesignSystem rather than KlyxShared so
//  KlyxShared remains strictly Foundation-only with zero SwiftUI dependency.
//

import SwiftUI

/// Supplies the integrated screens and file-picker views to `Features/`.
@MainActor
public protocol ScreenFactoryPort: AnyObject {
    func containersScreen() -> AnyView
    func repositoryScreen() -> AnyView
    func libraryScreen() -> AnyView
    func certificatesScreen() -> AnyView
    func signingSettingsScreen() -> AnyView
    /// Presents the system Files picker and returns only selected URLs to the feature.
    func credentialFilePicker(onPicked: @escaping ([URL]) -> Void) -> AnyView
    /// Presents the system Files picker filtered to .ipa / .tipa archives.
    func ipaFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView
    /// Presents the system Files picker filtered to `.klyxappbackup` / ZIP archives.
    func sandboxBackupFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView
    /// Presents the system Files picker filtered to encrypted `.klyxbackup` vaults.
    func vaultBackupFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView
    /// Supplies the system Shortcuts link without importing AppIntentsUI in Features/.
    func shortcutsLink() -> AnyView
}
