//
//  KlyxEnvironment.swift
//  KlyxShared
//
//  Single source of truth for app identity and on-disk layout.
//  Depends strictly on Foundation.
//

import Foundation

public enum Klyx {
    public static let bundleID = "com.klyxsign.app"
    public static let displayName = "KlyxSign"
    public static let urlScheme = "klyxsign"
    /// Canonical portal, source checkout, and license metadata.
    public static let websiteURL = "https://raynmahbub.github.io/KlyxSign/"
    public static let repositoryURL = "https://github.com/raynmahbub/KlyxSign"
    public static let sourceCodeURL = "https://github.com/raynmahbub/KlyxSign"
    public static let licenseName = "AGPL-3.0"
    /// The project's own published source feed, independent of any bootstrapper.
    public static let sourceFeedURL = "https://raynmahbub.github.io/KlyxSign/source.json"
    public static let betaFeedURL = "https://raynmahbub.github.io/KlyxSign/nightly.json"
    public static var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
    public static var userAgent: String { "KlyxSign/\(version) iOS" }
    /// Shared with the KlyxSandbox engines and the LiveProcess extension.
    public static let appGroupID = "group.com.klyxsign.app"

    /// Background refresh identifier, also declared in Config/Info.plist.
    public static let renewalTaskID = "com.klyxsign.renewal"
    /// Drag-and-drop transfer endpoint (see LocalTransferService).
    public static let transferHost = "klyxsign.local"
    public static let transferPort: UInt16 = 8080
    /// Default LocalDevVPN RPPairing endpoint; the signer setting may override the host.
    public static let pairingTunnelAddress = "10.7.0.1"
    public static let pairingTunnelPort: UInt16 = 49152

    public static var appGroupContainer: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupID)
    }
}

public enum KlyxPaths {
    private static let fm = FileManager.default

    public static var documents: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    public static var support: URL {
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    public static func dir(_ name: String, in base: URL = support) -> URL {
        let folder = base.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Where KlyxSignerUI's `Paths.certificates` points (Application Support/KlyxSign/Certificates).
    /// Must track Paths.support in Engines/KlyxSignerUI/Sources/AppState.swift: the signer UI
    /// writes there and this service reads back, so the two strings have to agree.
    public static var signerCertificates: URL {
        let folder = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign/Certificates", isDirectory: true)
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// The signer's state file, which holds the certificate list we mirror from.
    public static var signerStateFile: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KlyxSign/state.json")
    }

    /// App-owned location for imported IPAs. Never create or write to Documents/Inbox;
    /// iOS reserves that directory for incoming system handoffs.
    public static var stagedIPAs: URL {
        support.appendingPathComponent("StagedIPAs", isDirectory: true)
    }

    /// Immutable, content-addressed remote downloads, isolated from one-shot imports.
    public static var downloadedIPAs: URL {
        stagedIPAs.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Compatibility name for the app's received-file queue. The path is app-owned,
    /// not the iOS-managed Documents/Inbox directory.
    public static var inbox: URL { stagedIPAs }

    /// Signed output.
    public static var signed: URL { dir("Signed", in: documents) }

    /// Immutable cache of unmodified imported IPAs for 1-tap in-place refresh.
    public static var keptOriginals: URL { dir("keptOriginals") }

    /// Signer tweaks directory (`Application Support/KlyxSign/Tweaks`).
    public static var tweaks: URL { dir("Tweaks") }

    /// Temporary directory for exported `.klyxappbackup` sandbox archives.
    public static var sandboxBackups: URL { dir("SandboxBackups", in: fm.temporaryDirectory) }

    /// Scratch space for unpacking before install.
    public static var work: URL { dir("Work", in: fm.temporaryDirectory) }

    /// LiveContainer-style guest container storage, inside the app group so the
    /// KlyxSandbox engines and the LiveProcess extension can see the same files.
    public static var containers: URL {
        if let group = Klyx.appGroupContainer {
            return dir("Containers", in: group)
        }
        return dir("Containers")
    }
}

/// Host-level tab selection. Deliberately separate from KlyxSignerUI's `AppState.tab`
/// and LiveContainer's `SharedModel.selectedTab`: neither models the host's four tabs,
/// so each vendored view is embedded without letting it drive the host's selection.
///
/// The 2026-11 overhaul collapsed Library and Certificates into the Containers and
/// Settings tabs respectively (Home Screen apps live in Containers; certificate
/// management lives in Settings ▸ Signing & Apple Account). Deep links keep working:
/// `klyxsign://tab/library` and `klyxsign://tab/certificates` are accepted aliases
/// resolved by `KlyxDeepLink`.
public enum KlyxTab: Int, CaseIterable, Identifiable, Sendable {
    case discover, containers, sources, settings
    public var id: Int { rawValue }

    /// Stable string identifier used for persistence (launch tab, tab order).
    public var tabID: KlyxTabID {
        switch self {
        case .discover: return .discover
        case .containers: return .containers
        case .sources: return .sources
        case .settings: return .settings
        }
    }

    public init?(tabID: KlyxTabID) {
        switch tabID {
        case .discover: self = .discover
        case .containers: self = .containers
        case .sources: self = .sources
        case .settings: self = .settings
        }
    }

    public var title: String {
        switch self {
        case .discover: return "Discover"
        case .containers: return "Containers"
        case .sources: return "Sources"
        case .settings: return "Settings"
        }
    }

    public var systemImage: String {
        switch self {
        case .discover: return "globe"
        case .containers: return "shippingbox.fill"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .settings: return "gearshape.fill"
        }
    }
}
