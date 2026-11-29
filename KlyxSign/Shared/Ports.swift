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

    var isExpired: Bool {
        if let expiresAt { return expiresAt <= Date() }
        return (daysLeft ?? 0) <= 0
    }
}

/// How Apple ID enrollment behaves when Apple already has a development certificate.
/// The safe default reuses a matching on-device identity and never revokes a remote one.
enum CertificateConflictPolicy: String, CaseIterable, Codable, Hashable {
    case reuseExisting
    case promptUser
    case revokeAndReplace
}

enum CertificateConflictAction: String, CaseIterable, Hashable, Identifiable {
    case reuseExisting
    case importExistingP12
    case useSecondaryAppleID
    case revokeAndReplace

    var id: String { rawValue }

    var title: String {
        switch self {
        case .reuseExisting: return "Reuse the matching existing certificate"
        case .importExistingP12: return "Import existing .p12"
        case .useSecondaryAppleID: return "Use a secondary Apple ID"
        case .revokeAndReplace: return "Explicitly revoke & replace"
        }
    }
}

/// Non-secret facts returned by Apple Developer services about an active certificate.
struct AppleDevelopmentCertificateSummary: Identifiable, Hashable {
    var serialNumber: String
    var machineName: String
    var expiresAt: Date?

    var id: String { serialNumber }
}

/// An identity KlyxSign can actually use. The private key itself never crosses this port.
struct LocalSigningIdentitySummary: Hashable {
    var certificateID: UUID
    var serialNumber: String
    var expiresAt: Date?
    var hasPrivateKey: Bool
}

struct CertificateConflictContext: Hashable {
    var activeCertificates: [AppleDevelopmentCertificateSummary]
    var localIdentities: [LocalSigningIdentitySummary]
}

/// Structured, actionable prompt for a certificate conflict; it deliberately carries
/// no Apple ID, password, session token, private key, or certificate contents.
struct CertificateConflictPrompt: Identifiable, Hashable {
    var activeCertificates: [AppleDevelopmentCertificateSummary]
    var matchingIdentityID: UUID?
    var options: [CertificateConflictAction] = CertificateConflictAction.allCases

    var id: String { activeCertificates.map(\.serialNumber).sorted().joined(separator: "|") }
    var title: String { "Existing Apple development certificate found" }
    var warning: String {
        "Revoking a certificate stops every app signed with it from opening, including your bootstrapper."
    }
}

enum CertificateConflictResolution: Equatable {
    case proceed
    case reuseExisting(certificateID: UUID)
    /// Returned only after the caller explicitly selects revokeAndReplace.
    case allowReplacement
}

enum PortError: Error, LocalizedError, Equatable {
    case certificateConflict(CertificateConflictPrompt)
    case invalidCredentialHandoff(String)

    var errorDescription: String? {
        switch self {
        case .certificateConflict(let prompt):
            return "\(prompt.title). No certificate was revoked. Choose how to continue."
        case .invalidCredentialHandoff(let reason):
            return reason
        }
    }
}

/// Source-agnostic route to the user-mediated credential importer.
struct CredentialHandoffRoute: Identifiable, Hashable {
    var id = UUID()
}

struct CredentialHandoffRequest {
    var pkcs12URL: URL
    var provisioningProfileURL: URL
    var pairingRecordURL: URL?
    var password: String
    var nickname: String
}

struct CredentialHandoffReport: Equatable {
    var certificateNickname: String
    var certificateExpiresAt: Date
    var pairingImported: Bool
    var pairingWarning: String?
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
    case pairing

    var title: String {
        switch self {
        case .download: return "Downloading"
        case .sign: return "Signing"
        case .install: return "Installing"
        case .renewal: return "Renewing certificates"
        case .pairing: return "Pairing"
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

/// Reachability result for LocalDevVPN's RPPairing endpoint. This is a TCP probe,
/// not proof that a particular device is paired or that an install will succeed.
struct DeviceTunnelProbeResult: Equatable {
    var isReachable: Bool
    var endpoint: String
    var detail: String
    var checkedAt: Date

    static func connected(endpoint: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: true, endpoint: endpoint, detail: "Tunnel endpoint accepted a TCP connection.", checkedAt: checkedAt)
    }

    static func unreachable(endpoint: String, reason: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: false, endpoint: endpoint, detail: reason, checkedAt: checkedAt)
    }
}

enum DeviceTunnelStatus: Equatable {
    case unchecked
    case checking
    case connected
    case unavailable
}

enum DevicePairingStatus: Equatable {
    case notPaired
    case starting
    case waitingForConfirmation
    case codeAvailable
    case paired
    case unsupported
    case failed(String)
}

enum DeveloperModeReadiness: Equatable {
    case unverified
    case manualActionRequired
    /// Pairing completed through Apple's on-device flow, which requires Developer Mode.
    case confirmedByPairing
}

enum DevicePairingEvent: Equatable {
    case tunnelCheckStarted
    case tunnelCheckCompleted(DeviceTunnelProbeResult)
    case pairingStarted
    case pairingCodeReceived(String)
    case pairingCompleted
    case pairingFailed(String)
    case pairingCancelled
    case pairingUnsupported
}

struct DevicePairingSnapshot: Equatable {
    var tunnelStatus: DeviceTunnelStatus = .unchecked
    var pairingStatus: DevicePairingStatus = .notPaired
    var developerMode: DeveloperModeReadiness = .unverified
    var pairingCode: String?
    var tunnelEndpoint: String?
    var detail: String?

    mutating func apply(_ event: DevicePairingEvent) {
        switch event {
        case .tunnelCheckStarted:
            tunnelStatus = .checking
            detail = nil
        case .tunnelCheckCompleted(let result):
            tunnelStatus = result.isReachable ? .connected : .unavailable
            tunnelEndpoint = result.endpoint
            detail = result.detail
        case .pairingStarted:
            pairingStatus = .waitingForConfirmation
            developerMode = .manualActionRequired
            pairingCode = nil
            detail = "Open Settings and complete the on-device pairing prompt."
        case .pairingCodeReceived(let code):
            pairingStatus = .codeAvailable
            pairingCode = code
            detail = "Enter this code in the system pairing prompt."
        case .pairingCompleted:
            pairingStatus = .paired
            developerMode = .confirmedByPairing
            pairingCode = nil
            detail = "Pairing completed."
        case .pairingFailed(let reason):
            pairingStatus = .failed(reason)
            pairingCode = nil
            detail = reason
        case .pairingCancelled:
            pairingStatus = .notPaired
            pairingCode = nil
            developerMode = .unverified
            detail = "Pairing was cancelled."
        case .pairingUnsupported:
            pairingStatus = .unsupported
            pairingCode = nil
            detail = "On-device pairing requires iOS 27 or later."
        }
    }
}

enum DevicePairingError: LocalizedError, Equatable {
    case unsupportedOS
    case tunnelUnavailable(endpoint: String, reason: String)
    case alreadyPaired
    case pairingAlreadyRunning
    case invalidPairingCode
    case secureStorageFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedOS:
            return "On-device pairing requires iOS 27 or later."
        case .tunnelUnavailable(let endpoint, let reason):
            return "LocalDevVPN is not reachable at \(endpoint). Connect the tunnel and retry. \(reason)"
        case .alreadyPaired:
            return "This iPhone already has a pairing record."
        case .pairingAlreadyRunning:
            return "On-device pairing is already running."
        case .invalidPairingCode:
            return "The system returned an unexpected pairing code. Pairing was not shown in the Live Activity."
        case .secureStorageFailed(let reason):
            return "The pairing record was created but could not be secured: \(reason)"
        }
    }
}

/// Native device setup and pairing orchestration. UI receives immutable snapshots and
/// never imports Network, UIKit, Security, or any engine symbol.
@MainActor
protocol DevicePairingPort: AnyObject {
    var snapshot: DevicePairingSnapshot { get }
    var onSnapshotChange: (@MainActor (DevicePairingSnapshot) -> Void)? { get set }
    func refresh() async
    func probeTunnel() async -> DeviceTunnelProbeResult
    func probeTunnel(address: String) async -> DeviceTunnelProbeResult
    func beginPairing() async throws
    func cancelPairing()
    /// Opens KlyxSign's app settings page, useful for Local Network permission recovery.
    func openKlyxSignSettings()
    /// Requests the system Developer Mode settings page when the OS supports that URL.
    func openDeveloperModeSettings()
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

/// Apple account enrollment policy. Implemented by `AppleAccountEnrollmentService`.
@MainActor
protocol AppleAccountPort: AnyObject {
    var defaultConflictPolicy: CertificateConflictPolicy { get }
    func resolveCertificateConflict(_ context: CertificateConflictContext,
                                    policy: CertificateConflictPolicy?) throws -> CertificateConflictResolution
}

/// Imports a bootstrapper handoff bundle through Services/ without exposing disk or
/// keychain operations to Features/.
@MainActor
protocol CredentialHandoffPort: AnyObject {
    func importCredentials(_ request: CredentialHandoffRequest) async throws -> CredentialHandoffReport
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
    /// Presents the system Files picker and returns only selected URLs to the feature.
    func credentialFilePicker(onPicked: @escaping ([URL]) -> Void) -> AnyView
}
