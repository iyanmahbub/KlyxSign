//
//  KlyxEnvironment.swift
//  KlyxSign
//
//  Single source of truth for app identity and on-disk layout.
//
//  Note on paths: the single source of truth is KlyxSignerUI's `Paths`
//  (Engines/KlyxSignerUI/Sources/AppState.swift), which roots itself at
//  Application Support/KlyxSign. We do not duplicate its layout: KlyxSandbox and
//  KlyxSignerUI compile into this same module, so `Paths` can be used directly.
//  `KlyxPaths` below only adds the directories `Paths` does not model.
//

import Foundation
import SwiftUI

enum Klyx {
    static let bundleID = "com.klyxsign.app"
    static let displayName = "KlyxSign"
    static let urlScheme = "klyxsign"
    /// The project's own published source feed, independent of any bootstrapper.
    static let sourceFeedURL = "https://raynmahbub.github.io/KlyxSign/source.json"
    static let betaFeedURL = "https://raynmahbub.github.io/KlyxSign/nightly.json"
    static var version: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0" }
    static var userAgent: String { "KlyxSign/\(version) iOS" }
    /// Shared with the KlyxSandbox engines and the LiveProcess extension.
    static let appGroupID = "group.com.klyxsign.app"

    /// Background refresh identifier, also declared in Config/Info.plist.
    static let renewalTaskID = "com.klyxsign.renewal"
    /// Drag-and-drop transfer endpoint (see LocalTransferService).
    static let transferHost = "klyxsign.local"
    static let transferPort: UInt16 = 8080
    /// Default LocalDevVPN RPPairing endpoint; the signer setting may override the host.
    static let pairingTunnelAddress = "10.7.0.1"
    static let pairingTunnelPort: UInt16 = 49152

    static var appGroupContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }
}

enum KlyxPaths {
    private static let fm = FileManager.default

    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static var support: URL {
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static func dir(_ name: String, in base: URL = support) -> URL {
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Where KlyxSignerUI's `Paths.certificates` points (Application Support/KlyxSign/Certificates).
    /// Must track Paths.support in Engines/KlyxSignerUI/Sources/AppState.swift: the signer UI
    /// writes there and this service reads back, so the two strings have to agree.
    static var signerCertificates: URL {
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign/Certificates", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The signer's state file, which holds the certificate list we mirror from.
    static var signerStateFile: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign/state.json")
    }

    /// Inbox for IPAs handed to us by iOS (AirDrop/Files/share sheet).
    static var inbox: URL { dir("Inbox", in: documents) }

    /// Signed output.
    static var signed: URL { dir("Signed", in: documents) }

    /// Immutable cache of unmodified imported IPAs for 1-tap in-place refresh.
    static var keptOriginals: URL { dir("keptOriginals") }

    /// Signer tweaks directory (`Application Support/KlyxSign/Tweaks`).
    static var tweaks: URL { dir("Tweaks") }

    /// Temporary directory for exported `.klyxappbackup` sandbox archives.
    static var sandboxBackups: URL { dir("SandboxBackups", in: fm.temporaryDirectory) }

    /// Scratch space for unpacking before install.
    static var work: URL { dir("Work", in: fm.temporaryDirectory) }

    /// LiveContainer-style guest container storage, inside the app group so the
    /// KlyxSandbox engines and the LiveProcess extension can see the same files.
    static var containers: URL {
        if let group = Klyx.appGroupContainer {
            return dir("Containers", in: group)
        }
        return dir("Containers")
    }
}

/// Host-level tab selection. Deliberately separate from KlyxSignerUI's `AppState.tab`
/// and LiveContainer's `SharedModel.selectedTab`: neither models five tabs, so each
/// vendored view is embedded without letting it drive the host's selection.
enum KlyxTab: Int, CaseIterable, Identifiable {
    case containers, discover, library, certificates, settings
    var id: Int { rawValue }

    var title: String {
        switch self {
        case .containers: return "Containers"
        case .discover: return "Discover"
        case .library: return "Library"
        case .certificates: return "Certificates"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .containers: return "shippingbox.fill"
        case .discover: return "globe"
        case .library: return "square.stack.3d.up.fill"
        case .certificates: return "checkmark.seal.fill"
        case .settings: return "gearshape.fill"
        }
    }
}
