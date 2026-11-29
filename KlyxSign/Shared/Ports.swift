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

// MARK: - Capability ports

/// Signing. Implemented by `SigningEngineService`, which is the only place that
/// touches `KlyxSignerShim` / `sayo_*`.
protocol SigningEnginePort: AnyObject {
    /// False when there is no certificate the engine can unlock, so the UI can explain
    /// instead of offering a button that cannot work.
    var isReady: Bool { get }
    /// One sentence explaining `isReady`, produced by the engine itself. The UI shows
    /// this verbatim rather than its own guess at why signing is unavailable.
    var readinessNote: String { get }
    var state: SigningState { get }
    /// Signs the bundle in place with the certificate already mirrored to the engines.
    ///
    /// There is deliberately no `certificateID:` parameter: the C signer reads the
    /// mirrored `.p12` from the app-group suite, and offering a selector the engine
    /// would ignore is the kind of silent stub this codebase avoids.
    func sign(ipa: URL) async throws -> URL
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
    func importGuest(from ipa: URL) async throws -> GuestAppSummary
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

/// What a tunneled install attempt concluded. A plain value type so `App/` can act on
/// the result without naming the engine.
enum TunnelInstallOutcome {
    /// The router required a SpringBoard install; the tunnel delivered it.
    case installed(message: String)
    /// The router decided this app belongs in Containers. The downloaded IPA comes
    /// back so the caller can hand it to the ordinary routing flow instead of
    /// installing something to the home screen that policy says runs in-process.
    case runsInContainer(localIPA: URL, displayName: String)
}

/// On-device install through the pairing tunnel. Implemented by `DeviceInstallService`.
///
/// Separate from `DeviceTransportPort`, which is the LAN uploader: that one moves files
/// between a browser and the phone, this one puts a signed app onto the phone. Keeping
/// them apart is what lets `App/KlyxDeepLink.swift` start a `klyxsign://install` job
/// without reaching into `DeviceLink`.
///
/// `App/` is composition, not a strict layer -- `STRICT_DIRS` in
/// `Tools/klyx-arch-check.py` covers `Features/` and `DesignSystem/` only -- so naming
/// the engine there would not break a rule. The seam is for substitution and for
/// reading: the deep-link handler should say *what* it wants done, and one adapter
/// should be the only place that knows how.
protocol DeviceInstallPort: AnyObject {
    /// True only when the real tunnel static library is included in this build.
    /// This is a build capability, not a promise that a device is reachable.
    var isTunnelAvailable: Bool { get }
    /// True when an RPPairing file has been imported.
    var isPaired: Bool { get }
    /// Runs the tunnel handshake and reports what it found, without installing.
    func probe() async throws -> String
    /// Downloads the IPA, routes it through `SmartInstallRouter`, and signs + installs
    /// over the tunnel only when the plan requires a SpringBoard install. Container
    /// apps come back as `.runsInContainer` instead of being force-installed.
    /// `progress` receives (percent, stage) on the main queue.
    func installRemoteIPA(from remote: URL,
                          progress: @escaping (Int, String) -> Void) async throws -> TunnelInstallOutcome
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
