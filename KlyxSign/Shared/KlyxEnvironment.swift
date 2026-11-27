//
//  KlyxEnvironment.swift
//  KlyxSign
//
//  Single source of truth for app identity and on-disk layout.
//
//  Note on paths: KlyxSignerUI's own `Paths` (Engines/KlyxSignerUI/Sources/AppState.swift)
//  roots itself at Application Support/SayoSign. We deliberately do NOT reuse it, so a
//  user's existing SayoSign install is untouched; KlyxSign uses its own directory.
//  `AppState` is still the state object the vendored views read, and it keeps its own
//  layout internally — we only mirror where its files live so the background services
//  can find them.
//

import Foundation
import SwiftUI

enum Klyx {
    static let bundleID = "com.klyxsign.app"
    static let displayName = "KlyxSign"
    static let urlScheme = "klyxsign"
    /// Shared with the KlyxSandbox engines and the LiveProcess extension.
    static let appGroupID = "group.com.klyxsign.app"

    /// Background refresh identifier, also declared in Config/Info.plist.
    static let renewalTaskID = "com.klyxsign.renewal"
    /// Drag-and-drop transfer endpoint (see LocalTransferService).
    static let transferHost = "klyxsign.local"
    static let transferPort: UInt16 = 8080

    static var appGroupContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }
}

enum KlyxPaths {
    private static let fm = FileManager.default

    static var documents: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static var support: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    static func dir(_ name: String, in base: URL = support) -> URL {
        let u = base.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// Where KlyxSignerUI's `Paths.certificates` points (Application Support/SayoSign/Certificates).
    /// Kept as-is so the vendored certificate views and this file's sync service agree.
    static var signerCertificates: URL {
        let u = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SayoSign/Certificates", isDirectory: true)
        try? fm.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// SayoSign's state file, which holds the certificate list we mirror from.
    static var signerStateFile: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SayoSign/state.json")
    }

    /// Inbox for IPAs handed to us by iOS (AirDrop/Files/share sheet).
    static var inbox: URL { dir("Inbox", in: documents) }

    /// Signed output.
    static var signed: URL { dir("Signed", in: documents) }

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
