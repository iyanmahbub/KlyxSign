// swiftlint:disable file_length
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
    var version: String = ""
    var isRunning: Bool
    /// True when tweak injection is armed for this app (i.e. not in Safe Mode).
    var tweaksEnabled: Bool
    /// Names of configured `.dylib` / `.deb` tweaks attached to this guest.
    var configuredTweaks: [String] = []
    /// Per-app flag activated after rapid consecutive crashes with tweaks armed.
    var tweakSafeModeEnabled: Bool = false
    /// Consecutive launches with tweaks armed that terminated within the rapid-crash threshold.
    var consecutiveRapidCrashCount: Int = 0
}

/// Live certificate revocation / validity status from OCSP & X.509 inspection.
enum OCSPCertificateStatus: Codable, Equatable, Hashable, Sendable {
    case valid
    case revoked(reason: Date?)
    case expired
    case unknown(diagnostic: String)

    var pillTitle: String {
        switch self {
        case .valid: return "Valid"
        case .revoked: return "Revoked"
        case .expired: return "Expired"
        case .unknown: return "Unverified"
        }
    }

    var systemImage: String {
        switch self {
        case .valid: return "checkmark.seal.fill"
        case .revoked: return "xmark.octagon.fill"
        case .expired: return "clock.badge.xmark"
        case .unknown: return "questionmark.shield"
        }
    }

    var isTrustedForSigning: Bool {
        switch self {
        case .valid, .unknown: return true
        case .revoked, .expired: return false
        }
    }

    var detailText: String {
        switch self {
        case .valid:
            return "Verified active via Apple OCSP responder."
        case .revoked(let revokedDate):
            if let revokedDate {
                return "Revoked by Apple (\(revokedDate.formatted(date: .abbreviated, time: .shortened)))."
            }
            return "Revoked by Apple."
        case .expired:
            return "Certificate or profile validity period has ended."
        case .unknown(let diagnostic):
            let trimmed = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Revocation status has not been verified yet." : trimmed
        }
    }
}

enum ExpiryUrgency: String, Codable, Equatable, Hashable, Sendable {
    case healthy
    case expiringSoon
    case expired
}

struct ExpiryCountdown: Equatable, Hashable, Sendable {
    var text: String
    var urgency: ExpiryUrgency

    static func evaluate(until expiresAt: Date, now: Date = Date()) -> ExpiryCountdown {
        let remaining = expiresAt.timeIntervalSince(now)
        guard remaining > 0 else {
            return ExpiryCountdown(text: "Expired", urgency: .expired)
        }
        let totalMinutes = Int(remaining / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60
        if days > 0 {
            return ExpiryCountdown(text: "\(days)d \(hours)h left", urgency: .healthy)
        }
        if hours > 0 {
            return ExpiryCountdown(text: "\(hours)h left", urgency: .expiringSoon)
        }
        return ExpiryCountdown(text: "\(max(1, minutes))m left", urgency: .expiringSoon)
    }
}

struct CertificateTrustSnapshot: Identifiable, Equatable, Hashable, Sendable {
    var certificateID: String
    var status: OCSPCertificateStatus
    var responderURL: String?
    var checkedAt: Date?

    var id: String { certificateID }
}

/// A signing certificate the user has imported or created.
struct CertificateSummary: Identifiable, Hashable {
    var id: String
    var nickname: String
    var teamName: String = ""
    var serialNumber: String = ""
    var expiresAt: Date?
    var daysLeft: Int?
    /// True when the container engines can see this certificate (CertificateSyncService).
    var isMirroredToEngines: Bool
    var isSelected: Bool = false
    var trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet")
    var lastCheckedAt: Date?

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
    var expiresAt: Date?
    var certificateID: String?
    var certificateName: String = ""
    var trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet")
    var isContainerApp: Bool = false
    var hasKeptOriginal: Bool = false
    var overrides: SigningOverrides = .none
    var tweaks: [String] = []
    var tweakSafeModeEnabled: Bool = false
    var consecutiveRapidCrashCount: Int = 0

    func isExpiringOrUntrusted(withinHours: Int = 72, now: Date = Date()) -> Bool {
        switch trustStatus {
        case .revoked, .expired:
            return true
        case .valid, .unknown:
            break
        }
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= TimeInterval(withinHours * 3600)
    }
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
    var preflight: IPAPreflightReport?

    var summary: String {
        switch mode {
        case .container: return "Runs inside KlyxSign. Registration is separate from launch."
        case .springboard: return "Installs to the home screen: " + reasons.joined(separator: ", ")
        }
    }
}

// MARK: - Pre-Flight IPA Audit & Signing Overrides

enum PreflightStatus: String, CaseIterable, Codable, Hashable {
    case pass
    case warning
    case blocker
}

struct BinaryEncryptionSummary: Hashable {
    var isEncrypted: Bool
    var cryptIDs: [UInt32]
    var executableName: String

    var status: PreflightStatus { isEncrypted ? .blocker : .pass }

    var detail: String {
        if isEncrypted {
            let values = cryptIDs.map(String.init).joined(separator: ", ")
            return "FairPlay-encrypted binary (cryptid \(values)). Cannot be re-signed or launched on stock iOS devices."
        }
        return "Decrypted Mach-O binary (cryptid 0)."
    }
}

struct NestedTargetsInventory: Hashable {
    var appExtensions: [String]
    var watchApps: [String]
    var appGroups: [String]

    var hasAppExtensions: Bool { !appExtensions.isEmpty }
    var hasWatchApps: Bool { !watchApps.isEmpty }
    var hasAppGroups: Bool { !appGroups.isEmpty }
    var isEmpty: Bool { appExtensions.isEmpty && watchApps.isEmpty && appGroups.isEmpty }
}

struct CertificateCompatibilityReport: Hashable {
    var hasSelectedCertificate: Bool
    var certificateNickname: String?
    var profileName: String?
    var bundleIDMatches: Bool
    var deviceUDIDIncluded: Bool
    var isExpired: Bool
    var expiresAt: Date?
    var grantedAppGroups: [String]
    var missingAppGroups: [String]
    var issues: [String]

    func expiryCountdown(now: Date = Date()) -> String? {
        guard let expiresAt else { return nil }
        return Self.countdownString(until: expiresAt, now: now)
    }

    static func countdownString(until date: Date, now: Date = Date()) -> String {
        ExpiryCountdown.evaluate(until: date, now: now).text
    }

    var status: PreflightStatus {
        guard hasSelectedCertificate else { return .warning }
        if isExpired || !bundleIDMatches || !deviceUDIDIncluded { return .blocker }
        if !missingAppGroups.isEmpty || !issues.isEmpty { return .warning }
        return .pass
    }
}

struct IPAPreflightReport: Hashable {
    var displayName: String
    var bundleID: String
    var version: String
    var minimumOS: String
    var packageSizeBytes: Int64
    var architectures: [String]
    var encryption: BinaryEncryptionSummary
    var nestedTargets: NestedTargetsInventory
    var certificateCompatibility: CertificateCompatibilityReport

    var isSignable: Bool { !encryption.isEncrypted }

    var overallStatus: PreflightStatus {
        if encryption.isEncrypted || certificateCompatibility.status == .blocker {
            return .blocker
        }
        if nestedTargets.hasAppExtensions || nestedTargets.hasWatchApps
            || !certificateCompatibility.missingAppGroups.isEmpty
            || certificateCompatibility.status == .warning {
            return .warning
        }
        return .pass
    }

    var formattedPackageSize: String {
        ByteCountFormatter.string(fromByteCount: packageSizeBytes, countStyle: .file)
    }

    var suggestedOverrides: [SigningOverrideAction] {
        var actions: [SigningOverrideAction] = []
        if nestedTargets.hasAppExtensions { actions.append(.stripAppExtensions) }
        if nestedTargets.hasWatchApps { actions.append(.stripWatchApp) }
        if !certificateCompatibility.missingAppGroups.isEmpty
            || (nestedTargets.hasAppGroups && !certificateCompatibility.hasSelectedCertificate) {
            actions.append(.stripAppGroups)
        }
        return actions
    }
}

/// Per-attempt component stripping options applied only to the temporary working copy.
struct SigningOverrides: Codable, Equatable, Hashable {
    var stripAppExtensions = false
    var stripWatchApp = false
    var stripAppGroups = false

    static let none = SigningOverrides()

    var isEmpty: Bool {
        !stripAppExtensions && !stripWatchApp && !stripAppGroups
    }

    mutating func enable(_ action: SigningOverrideAction) {
        switch action {
        case .stripAppExtensions: stripAppExtensions = true
        case .stripWatchApp: stripWatchApp = true
        case .stripAppGroups: stripAppGroups = true
        }
    }

    func enabling(_ action: SigningOverrideAction) -> SigningOverrides {
        var copy = self
        copy.enable(action)
        return copy
    }

    func contains(_ action: SigningOverrideAction) -> Bool {
        switch action {
        case .stripAppExtensions: return stripAppExtensions
        case .stripWatchApp: return stripWatchApp
        case .stripAppGroups: return stripAppGroups
        }
    }
}

enum SigningOverrideAction: String, CaseIterable, Codable, Hashable, Identifiable {
    case stripAppExtensions
    case stripWatchApp
    case stripAppGroups

    var id: String { rawValue }

    var buttonTitle: String {
        switch self {
        case .stripAppExtensions: return "Sign Without App Extensions"
        case .stripWatchApp: return "Sign Without Watch App"
        case .stripAppGroups: return "Sign Without App Groups"
        }
    }

    var warningNote: String {
        switch self {
        case .stripAppExtensions:
            return "Removes PlugIns/*.appex from the working copy. Widgets and extensions will not be installed."
        case .stripWatchApp:
            return "Removes Watch/*.app from the working copy. The Watch companion app will not be installed."
        case .stripAppGroups:
            return "Strips com.apple.security.application-groups from working entitlements. Shared container data will not sync."
        }
    }
}

enum SigningRecoveryError: Error, LocalizedError, Equatable {
    case encryptedBinary(executableName: String, cryptIDs: [UInt32])
    case unsupportedAppExtensions([String])
    case unsupportedWatchApps([String])
    case missingAppGroups([String])

    var recoveryAction: SigningOverrideAction? {
        switch self {
        case .encryptedBinary: return nil
        case .unsupportedAppExtensions: return .stripAppExtensions
        case .unsupportedWatchApps: return .stripWatchApp
        case .missingAppGroups: return .stripAppGroups
        }
    }

    var errorDescription: String? {
        switch self {
        case .encryptedBinary(let executableName, let cryptIDs):
            let ids = cryptIDs.map(String.init).joined(separator: ", ")
            return "\(executableName) is FairPlay-encrypted (cryptid \(ids)) and cannot be re-signed or launched on stock iOS devices."
        case .unsupportedAppExtensions(let items):
            return "This IPA embeds app extensions (\(items.joined(separator: ", "))) that cannot be provisioned with one profile. Use Sign Without App Extensions to strip them from the working copy."
        case .unsupportedWatchApps(let items):
            return "This IPA embeds a Watch app (\(items.joined(separator: ", "))) that cannot be provisioned with one profile. Use Sign Without Watch App to strip it from the working copy."
        case .missingAppGroups(let groups):
            return "The active profile does not grant App Groups (\(groups.joined(separator: ", "))). Use Sign Without App Groups (shared container data will not sync)."
        }
    }
}

// MARK: - Anisette Source Models

struct AnisettePreset: Codable, Hashable, Identifiable {
    var name: String
    var url: String

    var id: String { url }

    static let curated: [AnisettePreset] = [
        AnisettePreset(name: "iloader (Mac)", url: "https://ani.iloader.app"),
        AnisettePreset(name: "jkcoxson (Mac)", url: "https://mac-ani.jkcoxson.com"),
        AnisettePreset(name: "SideStore (new)", url: "https://new.ani.sidestore.io")
    ]

    static let defaultURL = "https://ani.iloader.app"
}

enum AnisetteSourceMode: String, CaseIterable, Codable, Hashable, Identifiable {
    case automatic
    case communityServer
    case localAltServer
    case onDevice

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .communityServer: return "Community Server"
        case .localAltServer: return "Local AltServer"
        case .onDevice: return "On-Device"
        }
    }

    var summary: String {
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

enum AnisetteSource: Codable, Equatable, Hashable {
    case automatic(communityURL: String = AnisettePreset.defaultURL, localHost: String = "")
    case communityServer(url: String)
    case localAltServer(host: String)
    case onDevice

    var mode: AnisetteSourceMode {
        switch self {
        case .automatic: return .automatic
        case .communityServer: return .communityServer
        case .localAltServer: return .localAltServer
        case .onDevice: return .onDevice
        }
    }

    var displayName: String {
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

enum AnisetteEndpointCandidate: Equatable, Hashable, Sendable {
    case communityServer(URL)
    case localAltServer(URL)
    case onDevice

    var label: String {
        switch self {
        case .communityServer(let url): return url.absoluteString
        case .localAltServer(let url): return url.absoluteString
        case .onDevice: return "On-Device"
        }
    }
}

struct AnisetteClientInfo: Equatable, Hashable, Sendable {
    var protocolVersion: String
    var clientInfo: String
    var userAgent: String

    static let defaultClientInfo = "<MacBookPro16,1> <Mac OS X;14.5;23F79> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
    static let defaultUserAgent = "akd/1.0 CFNetwork/1496.0.7 Darwin/23.5.0"

    var isMacClient: Bool {
        clientInfo.contains("Mac OS X") || clientInfo.contains("macOS")
    }
}

struct AnisetteHealthReport: Equatable, Hashable {
    var source: AnisetteSource
    var isReachable: Bool
    var resolvedEndpoint: String
    var latencyMilliseconds: Int?
    var clientInfo: AnisetteClientInfo?
    var detail: String
    var checkedAt: Date

    var statusLabel: String { isReachable ? "Reachable" : "Unreachable" }
}

// MARK: - Keep-Original IPA Cache & 1-Tap In-Place Refresh

struct KeptOriginalsSettings: Codable, Equatable, Hashable, Sendable {
    static let defaultCapBytes: Int64 = 1_500_000_000
    static let capPresets: [Int64] = [
        500_000_000,
        1_500_000_000,
        3_000_000_000,
        5_000_000_000,
        10_000_000_000
    ]

    var keepOriginalIPAs: Bool = true
    var keptOriginalsStorageCapBytes: Int64 = KeptOriginalsSettings.defaultCapBytes

    static func formatBytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

struct KeptOriginalEntry: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var bundleID: String
    var displayName: String
    var version: String
    var fileName: String
    var sha256Hex: String
    var sizeBytes: Int64
    var createdAt: Date
    var lastAccessedAt: Date
    var isPinned: Bool

    var formattedSize: String {
        KeptOriginalsSettings.formatBytes(sizeBytes)
    }
}

struct KeptOriginalsUsageSummary: Equatable, Hashable, Sendable {
    var keepOriginalIPAs: Bool
    var usedBytes: Int64
    var capBytes: Int64
    var itemCount: Int
    var pinnedCount: Int

    var usageFraction: Double {
        guard capBytes > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedBytes) / Double(capBytes)))
    }

    var formattedUsed: String {
        KeptOriginalsSettings.formatBytes(usedBytes)
    }

    var formattedCap: String {
        KeptOriginalsSettings.formatBytes(capBytes)
    }
}

enum RefreshTargetMode: String, Codable, Equatable, Hashable, Sendable {
    case springBoard
    case guestContainer

    var title: String {
        self == .guestContainer ? "Container" : "Home Screen"
    }
}

struct SavedAppSigningRecipe: Codable, Equatable, Hashable, Sendable {
    var appID: String
    var originalSHA256Hex: String?
    var originalBundleID: String
    var effectiveBundleID: String
    var displayName: String
    var overrides: SigningOverrides
    var injectedTweaks: [String]
    var targetMode: RefreshTargetMode
    var requireTunnel: Bool
    var guestRelativePath: String?
    var updatedAt: Date
}

struct AppRefreshResult: Equatable, Hashable {
    var appID: String
    var displayName: String
    var bundleID: String
    var targetMode: RefreshTargetMode
    var certificateName: String
    var validUntil: Date?
    var appliedOverrides: SigningOverrides
    var appliedTweaks: [String]
    var outcomeMessage: String
}

struct BatchRefreshReport: Equatable, Hashable {
    var attempted: Int
    var refreshed: Int
    var missingOriginals: [String]
    var failures: [String]

    var summary: String {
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
}

enum AppRefreshError: LocalizedError, Equatable {
    case appNotFound(String)
    case originalMissing(appID: String, appName: String, bundleID: String)
    case originalCorrupted(appID: String, appName: String, bundleID: String)
    case noActiveIdentity(String)
    case bundleIDMismatch(expected: String, actual: String)

    var needsIPAPick: Bool {
        switch self {
        case .originalMissing, .originalCorrupted:
            return true
        case .appNotFound, .noActiveIdentity, .bundleIDMismatch:
            return false
        }
    }

    var errorDescription: String? {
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
    var overrides: SigningOverrides
    var customBundleID: String?
    var injectedTweaks: [URL]
    var targetContainer: Bool

    init(input: ReviewedIPA,
         expectedBundleID: String,
         certificateID: UUID,
         overrides: SigningOverrides = .none,
         customBundleID: String? = nil,
         injectedTweaks: [URL] = [],
         targetContainer: Bool = false) {
        self.input = input
        self.expectedBundleID = expectedBundleID
        self.certificateID = certificateID
        self.overrides = overrides
        self.customBundleID = customBundleID
        self.injectedTweaks = injectedTweaks
        self.targetContainer = targetContainer
    }
}

struct SignedIPAArtifact {
    let url: URL
    let metadata: IPAMetadataSummary
    let certificateID: UUID
    let certificateName: String
    let viaAppleID: Bool
    let localProvision: Bool
    let validUntil: Date
    var originalSHA256Hex: String = ""
    var originalBundleID: String = ""
    var overrides: SigningOverrides = .none
    var appliedTweaks: [String] = []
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
    /// Launches a guest for a single session with `.dylib` / `.deb` tweak injection
    /// skipped while keeping its configured tweaks intact so individual `.dylib`s can
    /// be toggled off cleanly.
    func launchWithoutTweaks(_ id: String) async throws
    func stopAll()
    /// Synchronously stages a picker/deep-link URL into app-owned Inbox while its
    /// security scope is live. Call this in the picker callback before starting a Task.
    func stageIncomingFile(from picked: URL) throws -> URL
    /// Copies a picked IPA into the inbox. Kept async for existing routing callers.
    func importIPA(from picked: URL) async throws -> URL
    /// Installs an IPA as a container guest: unpacks it and registers the .app
    /// under the guest roots so `launch(_:)` can run it in-process.
    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary
    func setTweaksEnabled(_ enabled: Bool, for guest: String)
    func setIndividualTweakEnabled(_ enabled: Bool, tweakName: String, for guest: String)
}

/// Network transport to the device / to a paired host. Implemented by
/// `DeviceTransportService` (wraps `LocalTransferService`).
protocol DeviceTransportPort: AnyObject {
    var isRunning: Bool { get }
    var endpoint: URL? { get }
    /// Six-digit session PIN that authorises uploads and WebDAV writes. Nil while stopped.
    var sessionPIN: String? { get }
    /// WebDAV mount URL (`http://<host>:<port>/dav/`). Nil while stopped.
    var webDAVURL: URL? { get }
    /// Files received over LAN in this session, newest first.
    var receivedFiles: [LANReceivedFile] { get }
    /// Scannable QR payload for the LAN base URL. Nil while stopped or when the URL
    /// does not fit the supported QR versions.
    var lanQRCode: QRCodeMatrix? { get }
    /// Fired whenever the session state above changes, so views can re-read it.
    var onChange: (() -> Void)? { get set }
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

// MARK: - Dual-Path App Delivery & LAN Transfer

/// Which transport a signed IPA is delivered over. `automatic` prefers the Rust
/// pairing tunnel and falls back to the loopback OTA server when the tunnel is
/// unavailable or fails its pre-flight handshake.
enum InstallTransportMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic
    case pairingTunnel
    case loopbackOTA

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: return "Auto (Tunnel → OTA)"
        case .pairingTunnel: return "Pairing Tunnel Only"
        case .loopbackOTA: return "Local OTA Only"
        }
    }

    var summary: String {
        switch self {
        case .automatic:
            return "Installs over the pairing tunnel when it is reachable, otherwise falls back to the loopback OTA server."
        case .pairingTunnel:
            return "Installs only over the Rust pairing tunnel. Fails when the tunnel or pairing record is unavailable."
        case .loopbackOTA:
            return "Serves the signed IPA from the loopback OTA server and opens the iOS install prompt."
        }
    }
}

/// One delivery progress sample. `fraction` is clamped to 0...1; `stage` is the
/// human-readable phase the sheet and Live Activity display.
struct DeliveryProgress: Equatable, Hashable, Sendable {
    var fraction: Double
    var stage: String

    init(fraction: Double, stage: String) {
        self.fraction = max(0, min(1, fraction))
        self.stage = stage
    }
}

/// Outcome of a dual-path delivery. `channel` says which transport actually carried
/// the package; `fellBackFromTunnel` is true when `automatic` mode abandoned the
/// pairing tunnel and used loopback OTA instead.
struct DeliveryOutcome: Equatable, Hashable, Sendable {
    var channel: DeliveryAttemptChannel
    var message: String
    var fellBackFromTunnel: Bool
}

/// Smart delivery coordinator. Implemented by `AppDeliveryCoordinator`, which wraps
/// the pairing-tunnel installer (`DeviceInstallPort`) and the loopback OTA server.
protocol AppDeliveryPort: AnyObject {
    var transportMode: InstallTransportMode { get set }
    var isOTAServerRunning: Bool { get }
    var otaManifestURL: URL? { get }
    var otaInstallURL: URL? { get }
    var onChange: (() -> Void)? { get set }
    // swiftlint:disable:next function_parameter_count
    func deliver(signedIPA: URL, bundleID: String, version: String, displayName: String, requireTunnel: Bool, progress: @escaping (DeliveryProgress) -> Void) async throws -> DeliveryOutcome
    func stopOTA()
}

/// File kinds the LAN transfer server accepts. `.other` covers anything the
/// transport filter let through without a recognised signature.
enum LANFileKind: String, Hashable, Sendable {
    case ipa
    case deb
    case dylib
    case p12
    case mobileprovision
    case other
}

/// One file received over LAN. `sha256Hex` is the server-computed digest of the
/// stored bytes; `kind` is the transport filter's classification, not a trust claim.
struct LANReceivedFile: Identifiable, Hashable, Sendable {
    var id: String
    var fileName: String
    var sizeBytes: Int64
    var sha256Hex: String
    var receivedAt: Date
    var kind: LANFileKind
}

/// QR module matrix, row-major, `true` for a dark module. Rendered by Features with
/// plain SwiftUI rectangles so no CoreImage or UIKit import is needed there.
struct QRCodeMatrix: Equatable, Hashable, Sendable {
    var modules: [[Bool]]
    var version: Int

    var size: Int { modules.count }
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

// MARK: - Deduplicated Multi-Source Discover Catalog, Guest Sandbox Backup & Tweak Safe-Mode

/// Category pills supported by the unified Discover catalog.
enum CatalogCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case all
    case utilities
    case social
    case emulators
    case media
    case developer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .utilities: return "Utilities"
        case .social: return "Social"
        case .emulators: return "Emulators"
        case .media: return "Media"
        case .developer: return "Developer"
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .utilities: return "wrench.and.screwdriver"
        case .social: return "bubble.left.and.bubble.right"
        case .emulators: return "gamecontroller"
        case .media: return "play.rectangle"
        case .developer: return "hammer"
        }
    }
}

/// Per-source feed health isolated so a malformed or unreachable JSON feed never
/// breaks the rest of the Discover catalog.
enum CatalogSourceHealthStatus: Codable, Equatable, Hashable, Sendable {
    case healthy(appCount: Int)
    case degraded(reason: String)
    case unreachable(reason: String)

    var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }

    var badgeTitle: String {
        switch self {
        case .healthy(let count): return "\(count) app(s)"
        case .degraded: return "Malformed JSON"
        case .unreachable: return "Unreachable"
        }
    }

    var diagnostic: String? {
        switch self {
        case .healthy: return nil
        case .degraded(let reason), .unreachable(let reason): return reason
        }
    }
}

/// Health snapshot for one subscribed repository source.
struct CatalogSourceHealth: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var url: String
    var isEnabled: Bool
    var lastCheckedAt: Date?
    var status: CatalogSourceHealthStatus
}

/// One downloadable build offered for a `bundleIdentifier` from a specific source feed.
struct CatalogAppOffering: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var sourceID: String
    var sourceName: String
    var version: String
    var releaseDate: String
    var sizeBytes: Int64
    var downloadURL: String
    var sha256: String?
    var releaseNotes: String

    var formattedSize: String {
        guard sizeBytes > 0 else { return "Size unknown" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

/// Unified app entry collapsed across all enabled AltStore / ESign / Feather JSON feeds
/// by `bundleIdentifier`, ranked with the highest semantic version as `defaultOffering`.
struct CatalogAppEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    var bundleIdentifier: String
    var name: String
    var developerName: String
    var subtitle: String
    var localizedDescription: String
    var iconURL: String?
    var tintColorHex: String?
    var screenshotURLs: [String]
    var category: CatalogCategory
    /// Sorted from highest semantic version to lowest; ties break deterministically.
    var offerings: [CatalogAppOffering]

    var id: String { bundleIdentifier.lowercased() }

    /// Highest semantic version offering across all enabled feeds.
    var defaultOffering: CatalogAppOffering? { offerings.first }

    /// Distinct source names offering this bundle identifier, preserving rank order.
    var sourceNames: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for offering in offerings where seen.insert(offering.sourceName).inserted {
            ordered.append(offering.sourceName)
        }
        return ordered
    }

    func matches(category filterCategory: CatalogCategory, searchQuery: String) -> Bool {
        if filterCategory != .all && category != filterCategory {
            return false
        }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(trimmed)
            || developerName.localizedCaseInsensitiveContains(trimmed)
            || bundleIdentifier.localizedCaseInsensitiveContains(trimmed)
    }
}

/// Snapshot of the deduplicated catalog alongside per-source health badges.
struct CatalogSnapshot: Equatable, Hashable, Sendable {
    var entries: [CatalogAppEntry]
    var sourceHealth: [CatalogSourceHealth]

    var unhealthySourceCount: Int {
        sourceHealth.filter { $0.isEnabled && !$0.status.isHealthy }.count
    }
}

/// Integrity record for one file inside a `.klyxappbackup` archive.
struct GuestSandboxBackupFileRecord: Codable, Equatable, Hashable, Sendable {
    var relativePath: String
    var sizeBytes: Int64
    var sha256Hex: String
}

/// Portable `backup-manifest.json` written to the root of every `.klyxappbackup` ZIP.
struct GuestSandboxBackupManifest: Codable, Equatable, Hashable, Sendable {
    static let currentFormatVersion = 1

    var formatVersion: Int = GuestSandboxBackupManifest.currentFormatVersion
    var bundleID: String
    var guestID: String
    var timestamp: Date
    var fileCount: Int
    var files: [GuestSandboxBackupFileRecord]

    var totalBytes: Int64 {
        files.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }
}

/// Outcome returned when restoring a `.klyxappbackup` archive into a guest container.
struct GuestSandboxRestoreReport: Equatable, Hashable, Sendable {
    var guestID: String
    var bundleID: String
    var restoredFileCount: Int
    var restoredBytes: Int64
    var backupTimestamp: Date

    var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: max(0, restoredBytes), countStyle: .file)
    }
}

enum GuestSandboxBackupError: LocalizedError, Equatable {
    case guestNotFound(String)
    case sandboxMissing(String)
    case invalidArchive(String)
    case missingManifest
    case unsupportedFormatVersion(Int)
    case bundleIDMismatch(expected: String, actual: String)
    case fileCountMismatch(expected: Int, actual: Int)
    case unexpectedEntry(String)
    case missingExpectedFile(String)
    case checksumMismatch(path: String, expected: String, actual: String)
    case archiveFailed(String)

    var errorDescription: String? {
        switch self {
        case .guestNotFound(let id):
            return "No guest app matches \(id)."
        case .sandboxMissing(let id):
            return "No container sandbox directory exists yet for \(id)."
        case .invalidArchive(let reason):
            return "Invalid .klyxappbackup archive: \(reason)"
        case .missingManifest:
            return "This archive is missing backup-manifest.json."
        case .unsupportedFormatVersion(let version):
            return "Backup format version \(version) is not supported by this version of KlyxSign."
        case .bundleIDMismatch(let expected, let actual):
            return "Backup bundle ID (\(actual)) does not match target guest (\(expected))."
        case .fileCountMismatch(let expected, let actual):
            return "Backup manifest expects \(expected) file(s), but archive contains \(actual)."
        case .unexpectedEntry(let path):
            return "Archive contains an unexpected or disallowed path (\(path))."
        case .missingExpectedFile(let path):
            return "Archive is missing declared file \(path)."
        case .checksumMismatch(let path, _, _):
            return "SHA-256 verification failed for \(path). Restore aborted without modifying app data."
        case .archiveFailed(let reason):
            return reason
        }
    }
}

/// Per-app rapid-crash tracking and Safe-Mode launch state for apps with `.dylib`/`.deb` tweaks.
struct TweakCrashGuardRecord: Codable, Equatable, Hashable, Sendable {
    static let rapidCrashWindowSeconds: TimeInterval = 5.0
    static let crashLoopThreshold = 2

    var appIdentifier: String
    var bundleID: String
    var displayName: String
    var hasInjectedTweaks: Bool
    var tweakSafeModeEnabled: Bool = false
    var consecutiveRapidCrashCount: Int = 0
    var activeLaunchStartedAt: Date?
    var skipTweaksForNextLaunch: Bool = false
    var lastCrashAt: Date?

    var promptTitle: String {
        "Safe Mode Available — Launch Without Tweaks"
    }

    var promptMessage: String {
        "\(displayName) terminated within \(Int(Self.rapidCrashWindowSeconds)) seconds of launch \(consecutiveRapidCrashCount) times in a row while tweaks were active. Launch without tweaks for this session so you can toggle faulty .dylib tweaks off cleanly."
    }
}

/// Per-guest container sandbox backup & restore port. Implemented by `GuestSandboxBackupService`.
@MainActor
protocol GuestContainerPort: AnyObject {
    var isWorking: Bool { get }
    var onChange: (() -> Void)? { get set }
    func exportGuestSandbox(guestID: String) async throws -> URL
    @discardableResult
    func restoreGuestSandbox(archiveURL: URL, toGuestID guestID: String) async throws -> GuestSandboxRestoreReport
}

/// Per-app rapid-crash loop detector and Safe-Mode launch coordinator for tweaked apps.
/// Implemented by `TweakCrashGuardService`.
@MainActor
protocol TweakCrashGuardPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func record(for appIdentifier: String) -> TweakCrashGuardRecord?
    func flaggedRecords() -> [TweakCrashGuardRecord]
    func noteLaunchStarted(appIdentifier: String, bundleID: String, displayName: String, hasInjectedTweaks: Bool, at date: Date)
    @discardableResult
    func noteProcessTerminated(appIdentifier: String, at date: Date) -> TweakCrashGuardRecord?
    func noteLaunchSurvivedThreshold(appIdentifier: String)
    func armSafeLaunchWithoutTweaks(for appIdentifier: String)
    func consumeSafeLaunchBypass(for appIdentifier: String) -> Bool
    func setTweakSafeModeEnabled(_ enabled: Bool, for appIdentifier: String)
    func clearCrashLoop(for appIdentifier: String)
}

/// Repository catalogue. Implemented by `RepositoryCatalogService`.
protocol RepositoryCatalogPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func sources() -> [SourceSummary]
    func sourceHealth() -> [CatalogSourceHealth]
    func setSourceEnabled(_ enabled: Bool, id: String)
    func addSource(_ raw: String) async throws
    func removeSource(_ id: String)
    func refreshCatalog() async -> CatalogSnapshot
    func catalogSnapshot() -> CatalogSnapshot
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
    func selectCertificate(_ id: String)
    func refresh() async -> RenewalReport
    /// Mirrors the current certificate into the shared suite the engines read.
    @discardableResult
    func syncToEngines() -> Bool
}

/// Live OCSP revocation verification and brief result caching. Implemented by `OCSPChecker`.
@MainActor
protocol CertificateTrustPort: AnyObject {
    var isChecking: Bool { get }
    var onChange: (() -> Void)? { get set }
    func cachedStatus(for certificateID: String) -> OCSPCertificateStatus
    func snapshot(for certificateID: String) -> CertificateTrustSnapshot
    func checkCertificate(_ certificateID: String, forceRefresh: Bool) async -> OCSPCertificateStatus
    func checkAllCertificates(forceRefresh: Bool) async -> [String: OCSPCertificateStatus]
    func refreshIfNeeded() async
}

/// Immutable cache of original imported IPAs with SHA-256 verification and LRU eviction.
/// Implemented by `KeptOriginalsStore`.
@MainActor
protocol KeptOriginalsPort: AnyObject {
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
protocol AppRefreshPort: AnyObject {
    var isRefreshing: Bool { get }
    var refreshingAppID: String? { get }
    var onChange: (() -> Void)? { get set }
    func refreshSignedApp(appID: String) async throws -> AppRefreshResult
    func refreshSignedApp(appID: String, suppliedIPA: URL) async throws -> AppRefreshResult
    func refreshAllExpiring() async -> BatchRefreshReport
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

/// Structured pre-flight IPA audit combining Mach-O encryption inspection, nested
/// target inventory, and certificate/profile compatibility without exposing disk
/// or engine APIs to Features/.
@MainActor
protocol IPAPreflightPort: AnyObject {
    func audit(ipa: ReviewedIPA) async throws -> IPAPreflightReport
}

/// Configurable Anisette source selection, fallback resolution, and health probes.
@MainActor
protocol AnisetteSourcePort: AnyObject {
    var currentSource: AnisetteSource { get }
    var presets: [AnisettePreset] { get }
    var isOnDeviceSupported: Bool { get }
    func setSource(_ source: AnisetteSource)
    func fallbackChain(for source: AnisetteSource) -> [AnisetteEndpointCandidate]
    func testSource(_ source: AnisetteSource) async -> AnisetteHealthReport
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
    /// Presents the system Files picker filtered to .ipa / .tipa archives.
    func ipaFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView
    /// Presents the system Files picker filtered to `.klyxappbackup` / ZIP archives.
    func sandboxBackupFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView
}
