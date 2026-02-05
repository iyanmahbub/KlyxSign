//
//  Compat.swift
//  KlyxSign
//
//  Shared `UTType` identifiers and active `UIWindowScene` presentation helpers
//  used across host services and picker flows.
//

import UIKit
import UniformTypeIdentifiers

extension UTType {
    static var ipa: UTType {
        UTType(filenameExtension: "ipa", conformingTo: .data) ?? .data
    }

    static var tipa: UTType {
        UTType(filenameExtension: "tipa", conformingTo: .data) ?? .data
    }

    static var p12: UTType {
        UTType.pkcs12
    }

    static var mobileprovision: UTType {
        UTType(filenameExtension: "mobileprovision", conformingTo: .data) ?? .data
    }

    static var deb: UTType {
        UTType(filenameExtension: "deb", conformingTo: .data) ?? .data
    }

    static var dylib: UTType {
        UTType(filenameExtension: "dylib", conformingTo: .data) ?? .data
    }

    static var lcFramework: UTType {
        UTType(filenameExtension: "framework", conformingTo: .package) ?? .package
    }

    /// Exported per-guest sandbox data archive (`.klyxappbackup`), declared in `Config/Info.plist`.
    static var klyxAppBackup: UTType {
        UTType(importedAs: "com.klyxsign.appbackup", conformingTo: .zip)
    }
}

extension UIApplication {
    @MainActor
    static var topViewController: UIViewController? {
        let activeScene = shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
            ?? shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first

        let keyWindow = activeScene?.windows.first(where: \.isKeyWindow)
            ?? activeScene?.windows.first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
