//
//  SettingsPorts.swift
//  KlyxShared
//
//  Settings and app-experience contracts: Preferences, clipboard, Anisette, kept-originals, automation, vault, and pipeline ports.
//  Public declarations retain the source-compatible KlyxShared contract.
//

// swiftlint:disable file_length
import Foundation

public enum PortError: Error, LocalizedError, Equatable, Sendable {
    case certificateConflict(CertificateConflictPrompt)
    case invalidCredentialHandoff(String)

    public var errorDescription: String? {
        switch self {
        case .certificateConflict(let prompt):
            return "\(prompt.title). No certificate was revoked. Choose how to continue."
        case .invalidCredentialHandoff(let reason):
            return reason
        }
    }
}

/// Report returned by a renewal sweep.
public struct RenewalReport: Sendable {
    public var checked: Int
    public var renewed: Int
    /// Certificates that can only be replaced by a user-initiated Apple ID sign-in.
    public var needsInteraction: Int
    /// Certificates inside the renewal window that nothing here can replace on its
    /// own: they are flagged for the user, never silently counted as "renewed".
    public var expiringSoon: Int
    public var failures: [String]

    public var summary: String {
        if checked == 0 { return "Nothing to check." }
        var parts = ["\u{2713} \(checked) checked"]
        if renewed > 0 { parts.append("\(renewed) renewed") }
        if expiringSoon > 0 { parts.append("\(expiringSoon) expiring soon") }
        if needsInteraction > 0 { parts.append("\(needsInteraction) need your Apple ID") }
        if !failures.isEmpty { parts.append("\(failures.count) failed") }
        return parts.joined(separator: " \u{00B7} ")
    }

    public init(checked: Int,
                renewed: Int,
                needsInteraction: Int,
                expiringSoon: Int,
                failures: [String]) {
        self.checked = checked
        self.renewed = renewed
        self.needsInteraction = needsInteraction
        self.expiringSoon = expiringSoon
        self.failures = failures
    }
}

/// What a restore put back, and what it could not.
public struct VaultRestoreReport: Sendable {
    public var sources: Int
    public var tweaks: Int
    public var certificates: Int
    /// Entries present in the archive that this build does not know how to restore.
    public var skipped: [String]

    public init(sources: Int,
                tweaks: Int,
                certificates: Int,
                skipped: [String]) {
        self.sources = sources
        self.tweaks = tweaks
        self.certificates = certificates
        self.skipped = skipped
    }
}

/// Progress phases reported to the Live Activity and to the UI.
public enum KlyxJob: String, Codable, Sendable {
    case download
    case sign
    case install
    case renewal
    case pairing

    public var title: String {
        switch self {
        case .download: return "Downloading"
        case .sign: return "Signing"
        case .install: return "Installing"
        case .renewal: return "Renewing certificates"
        case .pairing: return "Pairing"
        }
    }
}

public struct AnisettePreset: Codable, Hashable, Identifiable, Sendable {
    public var name: String
    public var url: String

    public var id: String { url }

    public static let curated: [AnisettePreset] = [
        AnisettePreset(name: "iloader (Mac)", url: "https://ani.iloader.app"),
        AnisettePreset(name: "jkcoxson (Mac)", url: "https://mac-ani.jkcoxson.com"),
        AnisettePreset(name: "SideStore (new)", url: "https://new.ani.sidestore.io")
    ]

    public static let defaultURL = "https://ani.iloader.app"

    public init(name: String,
                url: String) {
        self.name = name
        self.url = url
    }
}

public enum AnisetteSourceMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic
    case communityServer
    case localAltServer
    case onDevice

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .communityServer: return "Community Server"
        case .localAltServer: return "Local AltServer"
        case .onDevice: return "On-Device"
        }
    }

    public var summary: String {
        switch self {
        case .automatic:
            return "Fallback chain: configured community server, then LAN AltServer, then on-device fallback."
        case .communityServer:
            return "Uses a curated Mac-based community server or a custom HTTPS/HTTP URL."
        case .localAltServer:
            return "Connects to AltServer over LAN discovery or a custom host:6969 address."
        case .onDevice:
            return "Uses local device anisette data when supported by this build."
        }
    }
}

public enum AnisetteSource: Codable, Equatable, Hashable, Sendable {
    case automatic(communityURL: String = AnisettePreset.defaultURL, localHost: String = "")
    case communityServer(url: String)
    case localAltServer(host: String)
    case onDevice

    public var mode: AnisetteSourceMode {
        switch self {
        case .automatic: return .automatic
        case .communityServer: return .communityServer
        case .localAltServer: return .localAltServer
        case .onDevice: return .onDevice
        }
    }

    public var displayName: String {
        switch self {
        case .automatic:
            return "Automatic"
        case .communityServer(let url):
            return AnisettePreset.curated.first(where: { $0.url == url })?.name ?? url
        case .localAltServer(let host):
            let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Local AltServer (LAN)" : trimmed
        case .onDevice:
            return "On-Device"
        }
    }
}

public enum AnisetteEndpointCandidate: Equatable, Hashable, Sendable {
    case communityServer(URL)
    case localAltServer(URL)
    case onDevice

    public var label: String {
        switch self {
        case .communityServer(let url): return url.absoluteString
        case .localAltServer(let url): return url.absoluteString
        case .onDevice: return "On-Device"
        }
    }
}

public struct AnisetteClientInfo: Equatable, Hashable, Sendable {
    public var protocolVersion: String
    public var clientInfo: String
    public var userAgent: String

    public static let defaultClientInfo = "<MacBookPro16,1> <Mac OS X;14.5;23F79> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    public static let defaultUserAgent = "akd/1.0 CFNetwork/1496.0.7 Darwin/23.5.0"

    public var isMacClient: Bool {
        clientInfo.contains("Mac OS X") || clientInfo.contains("macOS")
    }

    public init(protocolVersion: String,
                clientInfo: String,
                userAgent: String) {
        self.protocolVersion = protocolVersion
        self.clientInfo = clientInfo
        self.userAgent = userAgent
    }
}

public struct AnisetteHealthReport: Equatable, Hashable, Sendable {
    public var source: AnisetteSource
    public var isReachable: Bool
    public var resolvedEndpoint: String
    public var latencyMilliseconds: Int?
    public var clientInfo: AnisetteClientInfo?
    public var detail: String
    public var checkedAt: Date

    public var statusLabel: String { isReachable ? "Reachable" : "Unreachable" }

    public init(source: AnisetteSource,
                isReachable: Bool,
                resolvedEndpoint: String,
                latencyMilliseconds: Int? = nil,
                clientInfo: AnisetteClientInfo? = nil,
                detail: String,
                checkedAt: Date) {
        self.source = source
        self.isReachable = isReachable
        self.resolvedEndpoint = resolvedEndpoint
        self.latencyMilliseconds = latencyMilliseconds
        self.clientInfo = clientInfo
        self.detail = detail
        self.checkedAt = checkedAt
    }
}

public struct KeptOriginalsSettings: Codable, Equatable, Hashable, Sendable {
    public static let defaultCapBytes: Int64 = 1_500_000_000
    public static let capPresets: [Int64] = [
        500_000_000,
        1_500_000_000,
        3_000_000_000,
        5_000_000_000,
        10_000_000_000
    ]

    public var keepOriginalIPAs: Bool = true
    public var keptOriginalsStorageCapBytes: Int64 = KeptOriginalsSettings.defaultCapBytes

    public static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    public init(keepOriginalIPAs: Bool = true,
                keptOriginalsStorageCapBytes: Int64 = KeptOriginalsSettings.defaultCapBytes) {
        self.keepOriginalIPAs = keepOriginalIPAs
        self.keptOriginalsStorageCapBytes = keptOriginalsStorageCapBytes
    }
}

public struct KeptOriginalEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var bundleID: String
    public var displayName: String
    public var version: String
    public var fileName: String
    public var sha256Hex: String
    public var sizeBytes: Int64
    public var createdAt: Date
    public var lastAccessedAt: Date
    public var isPinned: Bool

    public var formattedSize: String {
        KeptOriginalsSettings.formatBytes(sizeBytes)
    }

    public init(id: UUID,
                bundleID: String,
                displayName: String,
                version: String,
                fileName: String,
                sha256Hex: String,
                sizeBytes: Int64,
                createdAt: Date,
                lastAccessedAt: Date,
                isPinned: Bool) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.version = version
        self.fileName = fileName
        self.sha256Hex = sha256Hex
        self.sizeBytes = sizeBytes
        self.createdAt = createdAt
        self.lastAccessedAt = lastAccessedAt
        self.isPinned = isPinned
    }
}

public struct KeptOriginalsUsageSummary: Equatable, Hashable, Sendable {
    public var keepOriginalIPAs: Bool
    public var usedBytes: Int64
    public var capBytes: Int64
    public var itemCount: Int
    public var pinnedCount: Int

    public var usageFraction: Double {
        guard capBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(capBytes)))
    }

    public var formattedUsed: String {
        KeptOriginalsSettings.formatBytes(usedBytes)
    }

    public var formattedCap: String {
        KeptOriginalsSettings.formatBytes(capBytes)
    }

    public init(keepOriginalIPAs: Bool,
                usedBytes: Int64,
                capBytes: Int64,
                itemCount: Int,
                pinnedCount: Int) {
        self.keepOriginalIPAs = keepOriginalIPAs
        self.usedBytes = usedBytes
        self.capBytes = capBytes
        self.itemCount = itemCount
        self.pinnedCount = pinnedCount
    }
}

public enum RefreshTargetMode: String, Codable, Equatable, Hashable, Sendable {
    case springBoard
    case guestContainer

    public var title: String {
        self == .guestContainer ? "Container" : "Home Screen"
    }
}

public struct SavedAppSigningRecipe: Codable, Equatable, Hashable, Sendable {
    public var appID: String
    public var originalSHA256Hex: String?
    public var originalBundleID: String
    public var effectiveBundleID: String
    public var displayName: String
    public var overrides: SigningOverrides
    public var injectedTweaks: [String]
    public var targetMode: RefreshTargetMode
    public var requireTunnel: Bool
    public var guestRelativePath: String?
    public var updatedAt: Date

    public init(appID: String,
                originalSHA256Hex: String? = nil,
                originalBundleID: String,
                effectiveBundleID: String,
                displayName: String,
                overrides: SigningOverrides,
                injectedTweaks: [String],
                targetMode: RefreshTargetMode,
                requireTunnel: Bool,
                guestRelativePath: String? = nil,
                updatedAt: Date) {
        self.appID = appID
        self.originalSHA256Hex = originalSHA256Hex
        self.originalBundleID = originalBundleID
        self.effectiveBundleID = effectiveBundleID
        self.displayName = displayName
        self.overrides = overrides
        self.injectedTweaks = injectedTweaks
        self.targetMode = targetMode
        self.requireTunnel = requireTunnel
        self.guestRelativePath = guestRelativePath
        self.updatedAt = updatedAt
    }
}

public struct AppRefreshResult: Equatable, Hashable, Sendable {
    public var appID: String
    public var displayName: String
    public var bundleID: String
    public var targetMode: RefreshTargetMode
    public var certificateName: String
    public var validUntil: Date?
    public var appliedOverrides: SigningOverrides
    public var appliedTweaks: [String]
    public var outcomeMessage: String

    public init(appID: String,
                displayName: String,
                bundleID: String,
                targetMode: RefreshTargetMode,
                certificateName: String,
                validUntil: Date? = nil,
                appliedOverrides: SigningOverrides,
                appliedTweaks: [String],
                outcomeMessage: String) {
        self.appID = appID
        self.displayName = displayName
        self.bundleID = bundleID
        self.targetMode = targetMode
        self.certificateName = certificateName
        self.validUntil = validUntil
        self.appliedOverrides = appliedOverrides
        self.appliedTweaks = appliedTweaks
        self.outcomeMessage = outcomeMessage
    }
}

public struct BatchRefreshReport: Equatable, Hashable, Sendable {
    public var attempted: Int
    public var refreshed: Int
    public var missingOriginals: [String]
    public var failures: [String]

    public var summary: String {
        if attempted == 0 {
            return "No signed apps are currently expiring or untrusted."
        }
        var parts = ["\(refreshed) of \(attempted) refreshed"]
        if !missingOriginals.isEmpty {
            parts.append("\(missingOriginals.count) need original IPA")
        }
        if !failures.isEmpty {
            parts.append("\(failures.count) failed")
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    public init(attempted: Int,
                refreshed: Int,
                missingOriginals: [String],
                failures: [String]) {
        self.attempted = attempted
        self.refreshed = refreshed
        self.missingOriginals = missingOriginals
        self.failures = failures
    }
}

public enum AppRefreshError: LocalizedError, Equatable, Sendable {
    case appNotFound(String)
    case originalMissing(appID: String, appName: String, bundleID: String)
    case originalCorrupted(appID: String, appName: String, bundleID: String)
    case noActiveIdentity(String)
    case bundleIDMismatch(expected: String, actual: String)

    public var needsIPAPick: Bool {
        switch self {
        case .originalMissing, .originalCorrupted:
            return true
        case .appNotFound, .noActiveIdentity, .bundleIDMismatch:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .appNotFound(let appID):
            return "No signed or container app found for \(appID)."
        case .originalMissing(_, let appName, _):
            return "The original IPA for \(appName) is not in Kept Originals (it may have been evicted or cleared). Choose the original IPA from Files to refresh."
        case .originalCorrupted(_, let appName, _):
            return "The cached original IPA for \(appName) failed SHA-256 verification and was removed. Choose a clean IPA from Files to refresh."
        case .noActiveIdentity(let reason):
            return reason
        case .bundleIDMismatch(let expected, let actual):
            return "The selected IPA (\(actual)) does not match \(expected)."
        }
    }
}

/// Tactile feedback abstraction so SwiftUI features do not import UIKit.
@MainActor
public protocol FeedbackPort: AnyObject {
    func selection()
    func impact()
}

/// Encrypted backup. Implemented by `EncryptedVaultService`.
public protocol VaultBackupPort: AnyObject {
    /// Writes a password-protected `.klyxbackup` to a temporary location and hands
    /// back the URL for the share sheet.
    func export(password: String) async throws -> URL
    func restore(from archive: URL, password: String) async throws -> VaultRestoreReport
    /// Cheap check used to disable the Export button when there is nothing to save.
    func exportableItemCount() -> Int
}

/// Immutable cache of original imported IPAs with SHA-256 verification and LRU eviction.
/// Implemented by `KeptOriginalsStore`.
@MainActor
public protocol KeptOriginalsPort: AnyObject {
    var keepOriginalIPAs: Bool { get set }
    var keptOriginalsStorageCapBytes: Int64 { get set }
    var settings: KeptOriginalsSettings { get }
    var onChange: (() -> Void)? { get set }
    func updateSettings(_ settings: KeptOriginalsSettings)
    func entries() -> [KeptOriginalEntry]
    func usageSummary() -> KeptOriginalsUsageSummary
    func setPinned(_ pinned: Bool, id: UUID)
    func clearKeptOriginals()
}

/// 1-Tap In-Place Refresh for signed apps and guest container entries.
/// Implemented by `AppRefreshService`.
@MainActor
public protocol AppRefreshPort: AnyObject {
    var isRefreshing: Bool { get }
    var refreshingAppID: String? { get }
    var onChange: (() -> Void)? { get set }
    func refreshSignedApp(appID: String) async throws -> AppRefreshResult
    func refreshSignedApp(appID: String, suppliedIPA: URL) async throws -> AppRefreshResult
    func refreshAllExpiring() async -> BatchRefreshReport
}

/// Configurable Anisette source selection, fallback resolution, and health probes.
@MainActor
public protocol AnisetteSourcePort: AnyObject {
    var currentSource: AnisetteSource { get }
    var presets: [AnisettePreset] { get }
    var isOnDeviceSupported: Bool { get }
    func setSource(_ source: AnisetteSource)
    func fallbackChain(for source: AnisetteSource) -> [AnisetteEndpointCandidate]
    func testSource(_ source: AnisetteSource) async -> AnisetteHealthReport
}

/// Reads KlyxSign's first-party stable or nightly release feed. It never installs or
/// replaces the running app; the user remains in control of the sideload workflow.
public protocol SelfUpdatePort: AnyObject, Sendable {
    func check(channel: KlyxReleaseChannel, installedVersion: String) async throws -> KlyxSelfUpdateReport
}

/// Document-picker filter kinds exposed by `DocumentPickerPort` so `App/ScreenFactory.swift`
/// never imports `UniformTypeIdentifiers` or presents a platform picker directly.
public enum DocumentPickerKind: String, Sendable, CaseIterable {
    case anyCredentialOrItem
    case ipaArchive
    case sandboxBackup
    case vaultBackup
}

/// Presents the system document picker without leaking UIKit document pickers into
/// composition or feature layers. Implemented by `DocumentPickerService`.
@MainActor
public protocol DocumentPickerPort: AnyObject {
    func pick(_ kind: DocumentPickerKind, multiple: Bool, completion: @escaping ([URL]) -> Void)
}

/// What the clipboard appears to hold. Drives the one-tap floating banner.
public enum ClipboardOfferKind: String, CaseIterable, Codable, Hashable, Sendable {
    /// An `.ipa` / `.tipa` download URL.
    case ipaArchive
    /// An `itms-services://` manifest link.
    case itmsServices
    /// An AltStore/KlyxSign repository JSON feed URL.
    case repoSource
    /// A `github:owner/repo` shorthand for a GitHub releases feed.
    case githubShorthand

    public var title: String {
        switch self {
        case .ipaArchive: return "IPA download"
        case .itmsServices: return "iTunes install link"
        case .repoSource: return "Repository source"
        case .githubShorthand: return "GitHub source"
        }
    }

    public var systemImage: String {
        switch self {
        case .ipaArchive: return "shippingbox"
        case .itmsServices: return "arrow.down.app"
        case .repoSource: return "link.badge.plus"
        case .githubShorthand: return "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// One actionable clipboard payload. Created by the clipboard adapter after a
/// single privacy-respecting read; dismissed offers are remembered for the session.
public struct ClipboardOffer: Identifiable, Hashable, Sendable {
    public let id: UUID
    public var kind: ClipboardOfferKind
    /// The trimmed payload: an absolute URL string, or the raw `github:owner/repo` shorthand.
    public var payload: String
    /// Short human description, e.g. "Delta-3.2.1.ipa" or "github.com/rileytestut/Delta".
    public var detail: String

    public init(id: UUID = UUID(), kind: ClipboardOfferKind, payload: String, detail: String) {
        self.id = id
        self.kind = kind
        self.payload = payload
        self.detail = detail
    }
}

/// Appearance and experience preferences. Implemented by `AppearancePreferencesService`.
@MainActor
public protocol AppearancePort: AnyObject {
    var preferences: KlyxAppearancePreferences { get }
    var onChange: (() -> Void)? { get set }
    func update(_ preferences: KlyxAppearancePreferences)
    func resetToDefaults()
}

/// "How should an imported IPA be treated?" rules. Implemented by `SigningRulesService`.
@MainActor
public protocol SigningRulesPort: AnyObject {
    var rules: KlyxSigningRules { get }
    var onChange: (() -> Void)? { get set }
    func update(_ rules: KlyxSigningRules)
    func resetToDefaults()
}

/// Privacy-respecting clipboard inspection. Implemented by `ClipboardInsightService`.
/// Reads the clipboard once per poll window and never persists its contents.
@MainActor
public protocol ClipboardPort: AnyObject {
    /// The offer detected on the last poll, or nil when there is nothing actionable
    /// or the user already dismissed this exact payload this session.
    var currentOffer: ClipboardOffer? { get }
    /// Re-reads the clipboard. Cheap; the adapter caches per pasteboard change counter.
    func poll() async
    /// Hides the offer for this payload for the rest of the session.
    func dismissCurrentOffer()
    var onChange: (() -> Void)? { get set }
}

/// Live view of the OneView signing pipeline, fed by the same funnel that drives
/// the Live Activity. Implemented by `JobPipelineCenter` in App/ (it spans process
/// lifetime and the install flow); Features read it through this port only.
@MainActor
public protocol PipelineProgressPort: AnyObject {
    var isJobActive: Bool { get }
    var job: KlyxJob? { get }
    var progress: Double { get }
    var subject: String { get }
    var status: String { get }
    /// True once an install job ended and iOS was asked to take over.
    var handoffReady: Bool { get }
    var lastRunFailed: Bool { get }
    /// Bounded ring of ordered events (max 200) for the monospaced console.
    var events: [PipelineEvent] { get }
    /// Outcome of the last run, nil while idle or before the first run.
    var outcome: PipelineRunOutcome? { get }
    /// Installed by the install flow while it runs; cleared on reset.
    var retryHandler: (() -> Void)? { get set }
    /// Marks the point where iOS accepted an installation handoff (not an OS receipt).
    func markHandoffReady(subject: String)
    func stageState(for stage: PipelineStage) -> PipelineStageState
    func elapsedText(now: Date) -> String
    /// Full plain-text transcript for ShareLink / diagnostics export.
    func logTranscript() -> String
    /// Empties the log console without touching run state.
    func clearLog()
    /// Clears the finished-run presentation state (keeps the log).
    func reset()
}
