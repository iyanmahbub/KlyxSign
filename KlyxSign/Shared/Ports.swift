//
//  Ports.swift
//  KlyxSign
//
//  The only surface `Features/` and `DesignSystem/` are allowed to depend on.
//
//  WHY THIS FILE EXISTS
//  --------------------
//  KlyxSign hosts two vendored applications (LiveContainer, SayoSign) in one module.
//  That makes it very easy for a SwiftUI view to reach straight into `DataManager`,
//  `AppState`, `LCUtils` or `FileManager` and work — until a vendored file is
//  re-pinned, excluded, or renamed, and the failure surfaces far from the view that
//  caused it. The rule this file enforces is one-way and mechanical:
//
//      Features/, DesignSystem/  ->  Ports (this file)  <-  Services/, Storage/, App/
//
//  Everything in this file is written in terms of Foundation value types only. No
//  UIKit, no CryptoKit, no engine symbol, no file system access. That is what makes
//  the boundary checkable rather than aspirational: `RepositoryIntegrityTests` greps
//  Features/ for engine and system symbols and fails on a hit.
//
//  A port is a *capability*, not a mirror of the engine API. The DTOs below are
//  deliberately smaller than the engine's own models: if a view needs a new field it
//  is added here and filled in by the adapter, which keeps the dependency pointing
//  outward from the adapter rather than inward from the view.
//

import Foundation
import SwiftUI

// MARK: - Shared vocabulary

/// A guest application that exists inside KlyxSign's container storage.
struct GuestAppSummary: Identifiable, Hashable {
    /// Stable identity: the guest's relative bundle path.
    var id: String
    var bundleID: String
    var displayName: String
    var isRunning: Bool
    /// True when tweak injection is armed for this app (i.e. not in Safe Mode).
    var tweaksEnabled: Bool
}

/// A signing certificate the user has imported or created.
struct CertificateSummary: Identifiable, Hashable {
    var id: String
    var nickname: String
    var expiresAt: Date?
    var daysLeft: Int?
    /// True when the container engines can see this certificate (CertificateSyncService).
    var isMirroredToEngines: Bool

    var isExpired: Bool { (daysLeft ?? 0) <= 0 }
}

/// A repository the user has subscribed to.
struct SourceSummary: Identifiable, Hashable {
    var id: String
    var name: String
    var url: String
}

/// A downloadable app offered by a repository.
struct RepositoryAppSummary: Identifiable, Hashable {
    var id: String
    var name: String
    var bundleID: String
    var version: String
    var sourceName: String
}

/// One signed app in the local library.
struct SignedAppSummary: Identifiable, Hashable {
    var id: String
    var name: String
    var bundleID: String
    var version: String
    var signedAt: Date?
}

/// What an app bundle's Info.plist says it is. The ecosystem calls this "looking
/// inside an IPA" (IPALens, ipatool); here it is the shared answer every consumer
/// of that question uses instead of re-reading the plist.
struct IPAMetadataSummary: Hashable {
    var bundleID: String
    var displayName: String
    /// CFBundleShortVersionString, falling back to CFBundleVersion.
    var version: String
    /// MinimumOSVersion, empty when the bundle does not state one.
    var minimumOS: String
    var requiresiPhone: Bool
    /// UIDeviceFamily entries, as strings ("1" = iPhone, "2" = iPad).
    var deviceFamilies: [String]
}

/// A provisioning profile, reduced to what the user actually asks: whose, for
/// what, and until when.
struct ProvisioningSummary: Hashable {
    var name: String
    var teamName: String
    var appIDName: String
    /// Sorted entitlement keys, so the UI can diff two profiles cheaply.
    var entitlementKeys: [String]
    var expiresAt: Date?

    func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }
}

/// Outcome of asking the engines to sign something.
enum SigningState: Equatable {
    case idle
    /// `progress` is 0...1 when the engine reports it, otherwise nil.
    case running(progress: Double?)
    case finished(output: URL)
    case failed(reason: String)
}

/// Report returned by a renewal sweep.
struct RenewalReport {
    var checked: Int
    var renewed: Int
    /// Certificates that can only be replaced by a user-initiated Apple ID sign-in.
    var needsInteraction: Int
    /// Certificates inside the renewal window that nothing here can replace on its
    /// own: they are flagged for the user, never silently counted as "renewed".
    var expiringSoon: Int
    var failures: [String]

    var summary: String {
        if checked == 0 { return "Nothing to check." }
        var parts = ["\u{2713} \(checked) checked"]
        if renewed > 0 { parts.append("\(renewed) renewed") }
        if expiringSoon > 0 { parts.append("\(expiringSoon) expiring soon") }
        if needsInteraction > 0 { parts.append("\(needsInteraction) need your Apple ID") }
        if !failures.isEmpty { parts.append("\(failures.count) failed") }
        return parts.joined(separator: " \u{00B7} ")
    }
}

/// Report returned by an update check.
struct UpdateReport {
    var checked: Int
    var updates: [RepositoryAppSummary]

    var summary: String {
        if checked == 0 { return "No repositories to check." }
        return updates.isEmpty ? "\(checked) apps checked, all current." : "\(updates.count) of \(checked) have updates."
    }
}

/// What a restore put back, and what it could not.
struct VaultRestoreReport {
    var sources: Int
    var tweaks: Int
    var certificates: Int
    /// Entries present in the archive that this build does not know how to restore.
    var skipped: [String]
}

/// Progress phases reported to the Live Activity and to the UI.
enum KlyxJob: String, Codable {
    case download
    case sign
    case install
    case renewal

    var title: String {
        switch self {
        case .download: return "Downloading"
        case .sign: return "Signing"
        case .install: return "Installing"
        case .renewal: return "Renewing certificates"
        }
    }
}

/// Value type the sheet renders. Mirrors the routing decision without carrying the
/// engine's `InstallPlan` (which is declared in Services/ and therefore out of bounds
/// for Features/).
struct RouteDecision: Identifiable, Hashable {
    enum Mode: String, Hashable {
        case container
        case springboard

        var title: String { self == .container ? "Container" : "SpringBoard" }
    }

    var id = UUID()
    var mode: Mode
    var input: ReviewedIPA
    var requireTunnel: Bool
    var displayName: String
    var bundleID: String
    var version: String
    var hasPush: Bool
    var hasExtensions: Bool
    var reasons: [String]

    var summary: String {
        switch mode {
        case .container: return "Runs inside KlyxSign. Registration is separate from launch."
        case .springboard: return "Installs to the home screen: " + reasons.joined(separator: ", ")
        }
    }
}

// MARK: - Capability ports

/// Identifies the exact input bytes displayed for review. The SHA-256 is a
/// local consistency check; it does not establish origin or publisher trust.
struct ReviewedIPA: Hashable {
    let url: URL
    let sha256: Data
}

/// An explicit selection, not mutable engine defaults. No secret crosses the port.
struct ArchiveSignRequest {
    let input: ReviewedIPA
    let expectedBundleID: String
    let certificateID: UUID
}

struct SignedIPAArtifact {
    let url: URL
    let metadata: IPAMetadataSummary
    let certificateID: UUID
    let certificateName: String
    let viaAppleID: Bool
    let localProvision: Bool
    let validUntil: Date
}

@MainActor
protocol SigningEnginePort: AnyObject {
    var selectedID: UUID? { get }
    var isReady: Bool { get }
    var readinessNote: String { get }
    var state: SigningState { get }
    func sign(_ request: ArchiveSignRequest) async throws -> SignedIPAArtifact
}

/// Guest execution and container storage. Implemented by `ContainerRuntimeService`.
protocol ContainerRuntimePort: AnyObject {
    func guests() -> [GuestAppSummary]
    /// Launches a guest. Returns immediately; success or failure arrives on the
    /// next `guests()` read or through `SafeModePort`.
    func launch(_ id: String) async throws
    func stopAll()
    /// Copies a picked file into the inbox. The feature layer never sees a
    /// security-scoped URL or a file system call.
    func importIPA(from picked: URL) async throws -> URL
    /// Installs an IPA as a container guest: unpacks it and registers the .app
    /// under the guest roots so `launch(_:)` can run it in-process.
    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary
    func setTweaksEnabled(_ enabled: Bool, for guest: String)
}

/// Network transport to the device / to a paired host. Implemented by
/// `DeviceTransportService` (wraps `LocalTransferService`).
protocol DeviceTransportPort: AnyObject {
    var isRunning: Bool { get }
    var endpoint: URL? { get }
    func start() async throws
    func stop()
    /// Files dropped by the browser arrive here; the shell routes them.
    func setIncomingHandler(_ handler: @escaping (URL) -> Void)
    /// Fetches a remote IPA into the inbox and returns the local copy. Used by the
    /// `klyxsign://install?url=` deep link, which must not do its own networking.
    func downloadIPA(from remote: URL) async throws -> URL
}

/// Delivery of a signed IPA to the paired device, distinct from LAN transfer.
/// Routing, user confirmation and signing happen before this boundary.
protocol DeviceInstallPort: AnyObject {
    /// Build capability only; a real handshake is required before uploading.
    var isTunnelAvailable: Bool { get }
    var isPaired: Bool { get }
    func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws
}

enum DeliveryAttemptChannel: String, Hashable {
    case pairedDevice
    case overTheAir

    var title: String {
        self == .pairedDevice ? "Paired device" : "iOS install prompt"
    }
}

enum DeliveryAttemptStatus: String, Hashable {
    case preparing
    case devicePending
    case awaitingUserConfirmation
    case transportReported
    case outcomeUnknown

    var title: String {
        switch self {
        case .preparing: return "Preparing delivery"
        case .devicePending: return "Device result pending"
        case .awaitingUserConfirmation: return "iOS confirmation required"
        case .transportReported: return "Transport completed; verify device"
        case .outcomeUnknown: return "Delivery outcome unknown"
        }
    }
}

struct DeliveryAttemptSummary: Identifiable, Hashable {
    var id: UUID
    var createdAt: Date
    var bundleID: String
    var version: String
    var ipaSHA256: String
    var channel: DeliveryAttemptChannel
    var status: DeliveryAttemptStatus
}

/// Lets the UI inspect uncertain device-delivery attempts and record an explicit
/// human check. This never claims to query the operating system's app inventory.
protocol DeliveryRecoveryPort: AnyObject {
    func unresolvedAttempts() throws -> [DeliveryAttemptSummary]
    func recordDeviceCheck(installed: Bool, attemptID: UUID) throws
}

/// Encrypted backup. Implemented by `EncryptedVaultService`.
protocol VaultBackupPort: AnyObject {
    /// Writes a password-protected `.klyxbackup` to a temporary location and hands
    /// back the URL for the share sheet.
    func export(password: String) async throws -> URL
    func restore(from archive: URL, password: String) async throws -> VaultRestoreReport
    /// Cheap check used to disable the Export button when there is nothing to save.
    func exportableItemCount() -> Int
}

/// Repository catalogue. Implemented by `RepositoryCatalogService`.
protocol RepositoryCatalogPort: AnyObject {
    func sources() -> [SourceSummary]
    func addSource(_ raw: String) async throws
    func removeSource(_ id: String)
    func apps(from src: SourceSummary) async throws -> [RepositoryAppSummary]
    func checkForUpdates() async -> UpdateReport
}

/// Certificate lifecycle. Implemented by `CertificateService`.
protocol CertificatePort: AnyObject {
    func certificates() -> [CertificateSummary]
    func refresh() async -> RenewalReport
    /// Mirrors the current certificate into the shared suite the engines read.
    @discardableResult
    func syncToEngines() -> Bool
}

/// Signed-app library. Implemented by `LibraryService`.
protocol LibraryPort: AnyObject {
    func apps() -> [SignedAppSummary]
    func remove(_ id: String) throws
}

/// The "look inside" lens on IPAs and provisioning profiles. Implemented by
/// `ProfileLensService`. Pure inspection: no file system, no engine, so both the
/// router and tests can afford it and nothing downstream re-implements it.
protocol IPAInspecting: AnyObject {
    /// Summarises raw Info.plist bytes; nil when they do not parse.
    func summary(fromInfoPlist data: Data) -> IPAMetadataSummary?
    /// Summarises a .mobileprovision blob; nil when no plist can be peeled out.
    func summary(fromProvisioning blob: Data) -> ProvisioningSummary?
}

/// Safe Mode: launch bookkeeping plus the user-facing override. Implemented by
/// `SafeModeGuard` in App/ (it spans process lifetime, so it is a singleton).
protocol SafeModePort: AnyObject {
    var isActive: Bool { get }
    var faultingGuestName: String? { get }
    /// Whether the Safe Mode banner should be shown. Separate from `isActive`:
    /// "Keep off" keeps tweak injection disabled while hiding the banner.
    var isBannerVisible: Bool { get }
    func setActive(_ active: Bool)
    /// Hides the banner without touching the tweak-injection switch.
    func dismissBanner()
    /// Called by the runtime right before a launch; records that a session began.
    func noteLaunch(bundleID: String, guestName: String)
    /// Called when a guest reaches a healthy state (heartbeat). Clears the watchdog.
    func noteHealthy(bundleID: String)
}

/// Supplies the vendored screens.
///
/// This is the seam that lets `Features/` stay ignorant of the engines. The embeds
/// (`LCAppListView`, `SourcesView`, `LibraryView`, `CertificatesView`, `SettingsView`)
/// are upstream SwiftUI that read their state from `@EnvironmentObject`; there is no
/// way to express "show this upstream view" as a plain data call, so the composition
/// layer hands one back as `AnyView`. Everything *around* the embed (toolbars, banners,
/// sheets, status rows) is ordinary `Features/` code talking through the ports above.
///
/// The cost is one type-erased view per screen, which is deliberate: it is the only
/// way to keep the dependency arrow pointing outward. The benefit is that the
/// boundary test can be a grep instead of a code review.
protocol ScreenFactoryPort: AnyObject {
    func containersScreen() -> AnyView
    func repositoryScreen() -> AnyView
    func libraryScreen() -> AnyView
    func certificatesScreen() -> AnyView
    func signingSettingsScreen() -> AnyView
}
