// swiftlint:disable file_length
//
//  Ports.swift
//  KlyxShared
//
//  The only surface `Features/` and `DesignSystem/` are allowed to depend on.
//
//  WHY THIS FILE EXISTS
//  --------------------
//  KlyxSign hosts two vendored applications (LiveContainer, SayoSign) in one module.
//  That makes it very easy for a SwiftUI view to reach straight into `DataManager`,
//  `AppState`, `KlyxGuestLoader` or `FileManager` and work — until a vendored file is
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

// MARK: - Shared vocabulary

/// A guest application that exists inside KlyxSign's container storage.
public struct GuestAppSummary: Identifiable, Hashable, Sendable {
    /// Stable identity: the guest's relative bundle path.
    public var id: String
    public var bundleID: String
    public var displayName: String
    public var version: String = ""
    public var isRunning: Bool
    /// True when tweak injection is armed for this app (i.e. not in Safe Mode).
    public var tweaksEnabled: Bool
    /// Names of configured `.dylib` / `.deb` tweaks attached to this guest.
    public var configuredTweaks: [String] = []
    /// Per-app flag activated after rapid consecutive crashes with tweaks armed.
    public var tweakSafeModeEnabled: Bool = false
    /// Consecutive launches with tweaks armed that terminated within the rapid-crash threshold.
    public var consecutiveRapidCrashCount: Int = 0

    public init(id: String,
                bundleID: String,
                displayName: String,
                version: String = "",
                isRunning: Bool,
                tweaksEnabled: Bool,
                configuredTweaks: [String] = [],
                tweakSafeModeEnabled: Bool = false,
                consecutiveRapidCrashCount: Int = 0) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.version = version
        self.isRunning = isRunning
        self.tweaksEnabled = tweaksEnabled
        self.configuredTweaks = configuredTweaks
        self.tweakSafeModeEnabled = tweakSafeModeEnabled
        self.consecutiveRapidCrashCount = consecutiveRapidCrashCount
    }
}

/// Live certificate revocation / validity status from OCSP & X.509 inspection.
/// `crlReason` carries the RFC 5280 CRLReason code the OCSP responder reported
/// (0 unspecified … 10 aACompromise); nil when the responder omitted it.
public enum OCSPCertificateStatus: Codable, Equatable, Hashable, Sendable {
    case valid
    case revoked(reason: Date?, crlReason: Int?)
    case expired
    case unknown(diagnostic: String)

    /// Human-readable RFC 5280 CRLReason name, or a bounded numeric code for
    /// unassigned values. Returns nil when no reason was reported.
    public static func revocationReasonName(for crlReason: Int?) -> String? {
        guard let crlReason else { return nil }
        switch crlReason {
        case 0: return "unspecified"
        case 1: return "keyCompromise"
        case 2: return "cACompromise"
        case 3: return "affiliationChanged"
        case 4: return "superseded"
        case 5: return "cessationOfOperation"
        case 6: return "certificateHold"
        case 7: return "unused"
        case 8: return "removeFromCRL"
        case 9: return "privilegeWithdrawn"
        case 10: return "aACompromise"
        default: return "code \(crlReason)"
        }
    }

    public var pillTitle: String {
        switch self {
        case .valid: return "Valid"
        case .revoked: return "Revoked"
        case .expired: return "Expired"
        case .unknown: return "Unverified"
        }
    }

    public var systemImage: String {
        switch self {
        case .valid: return "checkmark.seal.fill"
        case .revoked: return "xmark.octagon.fill"
        case .expired: return "clock.badge.xmark"
        case .unknown: return "questionmark.shield"
        }
    }

    public var isTrustedForSigning: Bool {
        switch self {
        case .valid, .unknown: return true
        case .revoked, .expired: return false
        }
    }

    public var detailText: String {
        switch self {
        case .valid:
            return "Verified active via Apple OCSP responder."
        case .revoked(let revokedDate, let crlReason):
            let when = revokedDate.map { " (\($0.formatted(date: .abbreviated, time: .shortened)))" } ?? ""
            let why = Self.revocationReasonName(for: crlReason).map { " Reason: \($0)." } ?? ""
            return "Revoked by Apple\(when).\(why)"
        case .expired:
            return "Certificate or profile validity period has ended."
        case .unknown(let diagnostic):
            let trimmed = diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Revocation status has not been verified yet." : trimmed
        }
    }
}

public enum ExpiryUrgency: String, Codable, Equatable, Hashable, Sendable {
    case healthy
    case expiringSoon
    case expired
}

public struct ExpiryCountdown: Equatable, Hashable, Sendable {
    public var text: String
    public var urgency: ExpiryUrgency

    public static func evaluate(until expiresAt: Date, now: Date = Date()) -> ExpiryCountdown {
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

    public init(text: String,
                urgency: ExpiryUrgency) {
        self.text = text
        self.urgency = urgency
    }
}

public struct CertificateTrustSnapshot: Identifiable, Equatable, Hashable, Sendable {
    public var certificateID: String
    public var status: OCSPCertificateStatus
    public var responderURL: String?
    public var checkedAt: Date?

    public var id: String { certificateID }

    public init(certificateID: String,
                status: OCSPCertificateStatus,
                responderURL: String? = nil,
                checkedAt: Date? = nil) {
        self.certificateID = certificateID
        self.status = status
        self.responderURL = responderURL
        self.checkedAt = checkedAt
    }
}

/// A signing certificate the user has imported or created.
public struct CertificateSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var nickname: String
    public var teamName: String = ""
    public var serialNumber: String = ""
    public var expiresAt: Date?
    public var daysLeft: Int?
    /// True when the container engines can see this certificate (CertificateSyncService).
    public var isMirroredToEngines: Bool
    public var isSelected: Bool = false
    public var trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet")
    public var lastCheckedAt: Date?

    public var isExpired: Bool {
        if let expiresAt { return expiresAt <= Date() }
        return (daysLeft ?? 0) <= 0
    }

    public init(id: String,
                nickname: String,
                teamName: String = "",
                serialNumber: String = "",
                expiresAt: Date? = nil,
                daysLeft: Int? = nil,
                isMirroredToEngines: Bool,
                isSelected: Bool = false,
                trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet"),
                lastCheckedAt: Date? = nil) {
        self.id = id
        self.nickname = nickname
        self.teamName = teamName
        self.serialNumber = serialNumber
        self.expiresAt = expiresAt
        self.daysLeft = daysLeft
        self.isMirroredToEngines = isMirroredToEngines
        self.isSelected = isSelected
        self.trustStatus = trustStatus
        self.lastCheckedAt = lastCheckedAt
    }
}

/// How Apple ID enrollment behaves when Apple already has a development certificate.
/// The safe default reuses a matching on-device identity and never revokes a remote one.
public enum CertificateConflictPolicy: String, CaseIterable, Codable, Hashable, Sendable {
    case reuseExisting
    case promptUser
    case revokeAndReplace
}

public enum CertificateConflictAction: String, CaseIterable, Hashable, Identifiable, Sendable {
    case reuseExisting
    case importExistingP12
    case useSecondaryAppleID
    case revokeAndReplace

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .reuseExisting: return "Reuse the matching existing certificate"
        case .importExistingP12: return "Import existing .p12"
        case .useSecondaryAppleID: return "Use a secondary Apple ID"
        case .revokeAndReplace: return "Explicitly revoke & replace"
        }
    }
}

/// Non-secret facts returned by Apple Developer services about an active certificate.
public struct AppleDevelopmentCertificateSummary: Identifiable, Hashable, Sendable {
    public var serialNumber: String
    public var machineName: String
    public var expiresAt: Date?

    public var id: String { serialNumber }

    public init(serialNumber: String,
                machineName: String,
                expiresAt: Date? = nil) {
        self.serialNumber = serialNumber
        self.machineName = machineName
        self.expiresAt = expiresAt
    }
}

/// An identity KlyxSign can actually use. The private key itself never crosses this port.
public struct LocalSigningIdentitySummary: Hashable, Sendable {
    public var certificateID: UUID
    public var serialNumber: String
    public var expiresAt: Date?
    public var hasPrivateKey: Bool

    public init(certificateID: UUID,
                serialNumber: String,
                expiresAt: Date? = nil,
                hasPrivateKey: Bool) {
        self.certificateID = certificateID
        self.serialNumber = serialNumber
        self.expiresAt = expiresAt
        self.hasPrivateKey = hasPrivateKey
    }
}

public struct CertificateConflictContext: Hashable, Sendable {
    public var activeCertificates: [AppleDevelopmentCertificateSummary]
    public var localIdentities: [LocalSigningIdentitySummary]

    public init(activeCertificates: [AppleDevelopmentCertificateSummary],
                localIdentities: [LocalSigningIdentitySummary]) {
        self.activeCertificates = activeCertificates
        self.localIdentities = localIdentities
    }
}

/// Structured, actionable prompt for a certificate conflict; it deliberately carries
/// no Apple ID, password, session token, private key, or certificate contents.
public struct CertificateConflictPrompt: Identifiable, Hashable, Sendable {
    public var activeCertificates: [AppleDevelopmentCertificateSummary]
    public var matchingIdentityID: UUID?
    public var options: [CertificateConflictAction] = CertificateConflictAction.allCases

    public var id: String { activeCertificates.map(\.serialNumber).sorted().joined(separator: "|") }
    public var title: String { "Existing Apple development certificate found" }
    public var warning: String {
        "Revoking a certificate stops every app signed with it from opening, including your bootstrapper."
    }

    public init(activeCertificates: [AppleDevelopmentCertificateSummary],
                matchingIdentityID: UUID? = nil,
                options: [CertificateConflictAction] = CertificateConflictAction.allCases) {
        self.activeCertificates = activeCertificates
        self.matchingIdentityID = matchingIdentityID
        self.options = options
    }
}

public enum CertificateConflictResolution: Equatable, Sendable {
    case proceed
    case reuseExisting(certificateID: UUID)
    /// Returned only after the caller explicitly selects revokeAndReplace.
    case allowReplacement
}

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

/// Source-agnostic route to the user-mediated credential importer.
public struct CredentialHandoffRoute: Identifiable, Hashable, Sendable {
    public var id = UUID()

    public init(id: UUID = UUID()) {
        self.id = id
    }
}

public struct CredentialHandoffRequest: Sendable {
    public var pkcs12URL: URL
    public var provisioningProfileURL: URL
    public var pairingRecordURL: URL?
    public var password: String
    public var nickname: String

    public init(pkcs12URL: URL,
                provisioningProfileURL: URL,
                pairingRecordURL: URL? = nil,
                password: String,
                nickname: String) {
        self.pkcs12URL = pkcs12URL
        self.provisioningProfileURL = provisioningProfileURL
        self.pairingRecordURL = pairingRecordURL
        self.password = password
        self.nickname = nickname
    }
}

public struct CredentialHandoffReport: Equatable, Sendable {
    public var certificateNickname: String
    public var certificateExpiresAt: Date
    public var pairingImported: Bool
    public var pairingWarning: String?
    public var wasDuplicate: Bool

    public init(certificateNickname: String,
                certificateExpiresAt: Date,
                pairingImported: Bool,
                pairingWarning: String? = nil,
                wasDuplicate: Bool = false) {
        self.certificateNickname = certificateNickname
        self.certificateExpiresAt = certificateExpiresAt
        self.pairingImported = pairingImported
        self.pairingWarning = pairingWarning
        self.wasDuplicate = wasDuplicate
    }
}

/// A repository the user has subscribed to.
public struct SourceSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: String

    public init(id: String,
                name: String,
                url: String) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// A downloadable app offered by a repository.
public struct RepositoryAppSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var sourceName: String

    public init(id: String,
                name: String,
                bundleID: String,
                version: String,
                sourceName: String) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.sourceName = sourceName
    }
}

/// One signed app in the local library.
public struct SignedAppSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var signedAt: Date?
    public var expiresAt: Date?
    public var certificateID: String?
    public var certificateName: String = ""
    public var trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet")
    public var isContainerApp: Bool = false
    public var hasKeptOriginal: Bool = false
    public var overrides: SigningOverrides = .none
    public var tweaks: [String] = []
    public var tweakSafeModeEnabled: Bool = false
    public var consecutiveRapidCrashCount: Int = 0

    public func isExpiringOrUntrusted(withinHours: Int = 72, now: Date = Date()) -> Bool {
        switch trustStatus {
        case .revoked, .expired:
            return true
        case .valid, .unknown:
            break
        }
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSince(now) <= TimeInterval(withinHours * 3600)
    }

    public init(id: String,
                name: String,
                bundleID: String,
                version: String,
                signedAt: Date? = nil,
                expiresAt: Date? = nil,
                certificateID: String? = nil,
                certificateName: String = "",
                trustStatus: OCSPCertificateStatus = .unknown(diagnostic: "Not checked yet"),
                isContainerApp: Bool = false,
                hasKeptOriginal: Bool = false,
                overrides: SigningOverrides = .none,
                tweaks: [String] = [],
                tweakSafeModeEnabled: Bool = false,
                consecutiveRapidCrashCount: Int = 0) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.signedAt = signedAt
        self.expiresAt = expiresAt
        self.certificateID = certificateID
        self.certificateName = certificateName
        self.trustStatus = trustStatus
        self.isContainerApp = isContainerApp
        self.hasKeptOriginal = hasKeptOriginal
        self.overrides = overrides
        self.tweaks = tweaks
        self.tweakSafeModeEnabled = tweakSafeModeEnabled
        self.consecutiveRapidCrashCount = consecutiveRapidCrashCount
    }
}

/// What an app bundle's Info.plist says it is. The ecosystem calls this "looking
/// inside an IPA" (IPALens, ipatool); here it is the shared answer every consumer
/// of that question uses instead of re-reading the plist.
public struct IPAMetadataSummary: Hashable, Sendable {
    public var bundleID: String
    public var displayName: String
    /// CFBundleShortVersionString, falling back to CFBundleVersion.
    public var version: String
    /// MinimumOSVersion, empty when the bundle does not state one.
    public var minimumOS: String
    public var requiresiPhone: Bool
    /// UIDeviceFamily entries, as strings ("1" = iPhone, "2" = iPad).
    public var deviceFamilies: [String]

    public init(bundleID: String,
                displayName: String,
                version: String,
                minimumOS: String,
                requiresiPhone: Bool,
                deviceFamilies: [String]) {
        self.bundleID = bundleID
        self.displayName = displayName
        self.version = version
        self.minimumOS = minimumOS
        self.requiresiPhone = requiresiPhone
        self.deviceFamilies = deviceFamilies
    }
}

/// A provisioning profile, reduced to what the user actually asks: whose, for
/// what, and until when.
public struct ProvisioningSummary: Hashable, Sendable {
    public var name: String
    public var teamName: String
    public var appIDName: String
    /// Sorted entitlement keys, so the UI can diff two profiles cheaply.
    public var entitlementKeys: [String]
    public var expiresAt: Date?

    public func isExpired(now: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    public init(name: String,
                teamName: String,
                appIDName: String,
                entitlementKeys: [String],
                expiresAt: Date? = nil) {
        self.name = name
        self.teamName = teamName
        self.appIDName = appIDName
        self.entitlementKeys = entitlementKeys
        self.expiresAt = expiresAt
    }
}

/// Outcome of asking the engines to sign something.
public enum SigningState: Equatable, Sendable {
    case idle
    /// `progress` is 0...1 when the engine reports it, otherwise nil.
    case running(progress: Double?)
    case finished(output: URL)
    case failed(reason: String)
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

/// Report returned by an update check.
public struct UpdateReport: Sendable {
    public var checked: Int
    public var updates: [RepositoryAppSummary]

    public var summary: String {
        if checked == 0 { return "No repositories to check." }
        return updates.isEmpty ? "\(checked) apps checked, all current." : "\(updates.count) of \(checked) have updates."
    }

    public init(checked: Int,
                updates: [RepositoryAppSummary]) {
        self.checked = checked
        self.updates = updates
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

/// Value type the sheet renders. Mirrors the routing decision without carrying the
/// engine's `InstallPlan` (which is declared in Services/ and therefore out of bounds
/// for Features/).
public struct RouteDecision: Identifiable, Hashable, Sendable {
    public enum Mode: String, Hashable, Sendable {
        case container
        case springboard

        public var title: String { self == .container ? "Container" : "SpringBoard" }
    }

    public var id = UUID()
    public var mode: Mode
    public var input: ReviewedIPA
    public var requireTunnel: Bool
    public var displayName: String
    public var bundleID: String
    public var version: String
    public var hasPush: Bool
    public var hasExtensions: Bool
    public var reasons: [String]
    public var preflight: IPAPreflightReport?

    public var summary: String {
        switch mode {
        case .container: return "Runs inside KlyxSign. Registration is separate from launch."
        case .springboard: return "Installs to the home screen: " + reasons.joined(separator: ", ")
        }
    }

    public init(id: UUID = UUID(),
                mode: Mode,
                input: ReviewedIPA,
                requireTunnel: Bool,
                displayName: String,
                bundleID: String,
                version: String,
                hasPush: Bool,
                hasExtensions: Bool,
                reasons: [String],
                preflight: IPAPreflightReport? = nil) {
        self.id = id
        self.mode = mode
        self.input = input
        self.requireTunnel = requireTunnel
        self.displayName = displayName
        self.bundleID = bundleID
        self.version = version
        self.hasPush = hasPush
        self.hasExtensions = hasExtensions
        self.reasons = reasons
        self.preflight = preflight
    }
}

// MARK: - Pre-Flight IPA Audit & Signing Overrides

public enum PreflightStatus: String, CaseIterable, Codable, Hashable, Sendable {
    case pass
    case warning
    case blocker
}

public struct BinaryEncryptionSummary: Hashable, Sendable {
    public var isEncrypted: Bool
    public var cryptIDs: [UInt32]
    public var executableName: String

    public var status: PreflightStatus { isEncrypted ? .blocker : .pass }

    public var detail: String {
        if isEncrypted {
            let values = cryptIDs.map(String.init).joined(separator: ", ")
            return "FairPlay-encrypted binary (cryptid \(values)). Cannot be re-signed or launched on stock iOS devices."
        }
        return "Decrypted Mach-O binary (cryptid 0)."
    }

    public init(isEncrypted: Bool,
                cryptIDs: [UInt32],
                executableName: String) {
        self.isEncrypted = isEncrypted
        self.cryptIDs = cryptIDs
        self.executableName = executableName
    }
}

public struct NestedTargetsInventory: Hashable, Sendable {
    public var appExtensions: [String]
    public var watchApps: [String]
    public var appGroups: [String]

    public var hasAppExtensions: Bool { !appExtensions.isEmpty }
    public var hasWatchApps: Bool { !watchApps.isEmpty }
    public var hasAppGroups: Bool { !appGroups.isEmpty }
    public var isEmpty: Bool { appExtensions.isEmpty && watchApps.isEmpty && appGroups.isEmpty }

    public init(appExtensions: [String],
                watchApps: [String],
                appGroups: [String]) {
        self.appExtensions = appExtensions
        self.watchApps = watchApps
        self.appGroups = appGroups
    }
}

public struct CertificateCompatibilityReport: Hashable, Sendable {
    public var hasSelectedCertificate: Bool
    public var certificateNickname: String?
    public var profileName: String?
    public var bundleIDMatches: Bool
    public var deviceUDIDIncluded: Bool
    public var isExpired: Bool
    public var expiresAt: Date?
    public var grantedAppGroups: [String]
    public var missingAppGroups: [String]
    public var issues: [String]

    public func expiryCountdown(now: Date = Date()) -> String? {
        guard let expiresAt else { return nil }
        return Self.countdownString(until: expiresAt, now: now)
    }

    public static func countdownString(until date: Date, now: Date = Date()) -> String {
        ExpiryCountdown.evaluate(until: date, now: now).text
    }

    public var status: PreflightStatus {
        guard hasSelectedCertificate else { return .warning }
        if isExpired || !bundleIDMatches || !deviceUDIDIncluded { return .blocker }
        if !missingAppGroups.isEmpty || !issues.isEmpty { return .warning }
        return .pass
    }

    public init(hasSelectedCertificate: Bool,
                certificateNickname: String? = nil,
                profileName: String? = nil,
                bundleIDMatches: Bool,
                deviceUDIDIncluded: Bool,
                isExpired: Bool,
                expiresAt: Date? = nil,
                grantedAppGroups: [String],
                missingAppGroups: [String],
                issues: [String]) {
        self.hasSelectedCertificate = hasSelectedCertificate
        self.certificateNickname = certificateNickname
        self.profileName = profileName
        self.bundleIDMatches = bundleIDMatches
        self.deviceUDIDIncluded = deviceUDIDIncluded
        self.isExpired = isExpired
        self.expiresAt = expiresAt
        self.grantedAppGroups = grantedAppGroups
        self.missingAppGroups = missingAppGroups
        self.issues = issues
    }
}

public struct IPAPreflightReport: Hashable, Sendable {
    public var displayName: String
    public var bundleID: String
    public var version: String
    public var minimumOS: String
    public var packageSizeBytes: Int64
    public var architectures: [String]
    public var encryption: BinaryEncryptionSummary
    public var nestedTargets: NestedTargetsInventory
    public var certificateCompatibility: CertificateCompatibilityReport
    /// Permissions declared by the bundle, derived from Info.plist usage strings,
    /// UIBackgroundModes and (when present) the archived entitlements. Shown as the
    /// Privacy Nutrition Label before signing.
    public var privacy: PrivacyNutritionLabel

    public var isSignable: Bool { !encryption.isEncrypted }

    public var overallStatus: PreflightStatus {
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

    public var formattedPackageSize: String {
        ByteCountFormatter.string(fromByteCount: packageSizeBytes, countStyle: .file)
    }

    public var suggestedOverrides: [SigningOverrideAction] {
        var actions: [SigningOverrideAction] = []
        if nestedTargets.hasAppExtensions { actions.append(.stripAppExtensions) }
        if nestedTargets.hasWatchApps { actions.append(.stripWatchApp) }
        if !certificateCompatibility.missingAppGroups.isEmpty
            || (nestedTargets.hasAppGroups && !certificateCompatibility.hasSelectedCertificate) {
            actions.append(.stripAppGroups)
        }
        return actions
    }

    public init(displayName: String,
                bundleID: String,
                version: String,
                minimumOS: String,
                packageSizeBytes: Int64,
                architectures: [String],
                encryption: BinaryEncryptionSummary,
                nestedTargets: NestedTargetsInventory,
                certificateCompatibility: CertificateCompatibilityReport,
                privacy: PrivacyNutritionLabel = .empty) {
        self.displayName = displayName
        self.bundleID = bundleID
        self.version = version
        self.minimumOS = minimumOS
        self.packageSizeBytes = packageSizeBytes
        self.architectures = architectures
        self.encryption = encryption
        self.nestedTargets = nestedTargets
        self.certificateCompatibility = certificateCompatibility
        self.privacy = privacy
    }
}

/// Per-attempt component stripping options applied only to the temporary working copy.
public struct SigningOverrides: Codable, Equatable, Hashable, Sendable {
    public var stripAppExtensions = false
    public var stripWatchApp = false
    public var stripAppGroups = false

    public static let none = SigningOverrides()

    public var isEmpty: Bool {
        !stripAppExtensions && !stripWatchApp && !stripAppGroups
    }

    public mutating func enable(_ action: SigningOverrideAction) {
        switch action {
        case .stripAppExtensions: stripAppExtensions = true
        case .stripWatchApp: stripWatchApp = true
        case .stripAppGroups: stripAppGroups = true
        }
    }

    public func enabling(_ action: SigningOverrideAction) -> SigningOverrides {
        var copy = self
        copy.enable(action)
        return copy
    }

    public func contains(_ action: SigningOverrideAction) -> Bool {
        switch action {
        case .stripAppExtensions: return stripAppExtensions
        case .stripWatchApp: return stripWatchApp
        case .stripAppGroups: return stripAppGroups
        }
    }

    public init(stripAppExtensions: Bool = false,
                stripWatchApp: Bool = false,
                stripAppGroups: Bool = false) {
        self.stripAppExtensions = stripAppExtensions
        self.stripWatchApp = stripWatchApp
        self.stripAppGroups = stripAppGroups
    }
}

public enum SigningOverrideAction: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case stripAppExtensions
    case stripWatchApp
    case stripAppGroups

    public var id: String { rawValue }

    public var buttonTitle: String {
        switch self {
        case .stripAppExtensions: return "Sign Without App Extensions"
        case .stripWatchApp: return "Sign Without Watch App"
        case .stripAppGroups: return "Sign Without App Groups"
        }
    }

    public var warningNote: String {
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

public enum SigningRecoveryError: Error, LocalizedError, Equatable, Sendable {
    case encryptedBinary(executableName: String, cryptIDs: [UInt32])
    case unsupportedAppExtensions([String])
    case unsupportedWatchApps([String])
    case missingAppGroups([String])

    public var recoveryAction: SigningOverrideAction? {
        switch self {
        case .encryptedBinary: return nil
        case .unsupportedAppExtensions: return .stripAppExtensions
        case .unsupportedWatchApps: return .stripWatchApp
        case .missingAppGroups: return .stripAppGroups
        }
    }

    public var errorDescription: String? {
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

// MARK: - Keep-Original IPA Cache & 1-Tap In-Place Refresh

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

// MARK: - Capability ports

/// Identifies the exact input bytes displayed for review. The SHA-256 is a
/// local consistency check; it does not establish origin or publisher trust.
public struct ReviewedIPA: Hashable, Sendable {
    public let url: URL
    public let sha256: Data

    public init(url: URL,
                sha256: Data) {
        self.url = url
        self.sha256 = sha256
    }
}

/// An explicit selection, not mutable engine defaults. No secret crosses the port.
public struct ArchiveSignRequest: Sendable {
    public let input: ReviewedIPA
    public let expectedBundleID: String
    public let certificateID: UUID
    public var overrides: SigningOverrides
    public var customBundleID: String?
    public var injectedTweaks: [URL]
    public var targetContainer: Bool

    public init(input: ReviewedIPA,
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

public struct SignedIPAArtifact: Sendable {
    public let url: URL
    public let metadata: IPAMetadataSummary
    public let certificateID: UUID
    public let certificateName: String
    public let viaAppleID: Bool
    public let localProvision: Bool
    public let validUntil: Date
    public var originalSHA256Hex: String = ""
    public var originalBundleID: String = ""
    public var overrides: SigningOverrides = .none
    public var appliedTweaks: [String] = []

    public init(url: URL,
                metadata: IPAMetadataSummary,
                certificateID: UUID,
                certificateName: String,
                viaAppleID: Bool,
                localProvision: Bool,
                validUntil: Date,
                originalSHA256Hex: String = "",
                originalBundleID: String = "",
                overrides: SigningOverrides = .none,
                appliedTweaks: [String] = []) {
        self.url = url
        self.metadata = metadata
        self.certificateID = certificateID
        self.certificateName = certificateName
        self.viaAppleID = viaAppleID
        self.localProvision = localProvision
        self.validUntil = validUntil
        self.originalSHA256Hex = originalSHA256Hex
        self.originalBundleID = originalBundleID
        self.overrides = overrides
        self.appliedTweaks = appliedTweaks
    }
}

@MainActor
public protocol SigningEnginePort: AnyObject {
    var selectedID: UUID? { get }
    var isReady: Bool { get }
    var readinessNote: String { get }
    var state: SigningState { get }
    func sign(_ request: ArchiveSignRequest) async throws -> SignedIPAArtifact
}

/// Guest execution and container storage. Implemented by `ContainerRuntimeService`.
public protocol ContainerRuntimePort: AnyObject {
    func guests() -> [GuestAppSummary]
    /// Launches a guest. Returns immediately; success or failure arrives on the
    /// next `guests()` read or through `SafeModePort`.
    func launch(_ id: String) async throws
    /// Launches a guest for a single session with `.dylib` / `.deb` tweak injection
    /// skipped while keeping its configured tweaks intact so individual `.dylib`s can
    /// be toggled off cleanly.
    func launchWithoutTweaks(_ id: String) async throws
    func stopAll()
    /// Synchronously stages a picker/deep-link URL into app-owned storage while its
    /// security scope is live. Call this in the picker callback before starting a Task.
    func stageIncomingFile(from picked: URL) throws -> URL
    /// Stages a picked file under a unique app-owned name so it cannot overwrite another handoff.
    func stageUniqueIncomingFile(from picked: URL) throws -> URL
    /// Removes a one-shot staged IPA after cancellation or successful handoff. Content-addressed download cache entries are retained.
    func discardStagedIPA(_ url: URL)
    /// Removes an app-owned staging copy such as a credential file; never deletes the provider's original.
    func discardStagedFile(_ url: URL)
    /// Copies a picked IPA into app-owned staging. Kept async for existing routing callers.
    func importIPA(from picked: URL) async throws -> URL
    /// Installs an IPA as a container guest: unpacks it and registers the .app
    /// under the guest roots so `launch(_:)` can run it in-process.
    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary
    func setTweaksEnabled(_ enabled: Bool, for guest: String)
    func setIndividualTweakEnabled(_ enabled: Bool, tweakName: String, for guest: String)
}

/// Network transport to the device / to a paired host. Implemented by
/// `DeviceTransportService` (wraps `LocalTransferService`).
public protocol DeviceTransportPort: AnyObject {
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
    /// Fetches an IPA into app-owned staging. A feed checksum, when supplied, is
    /// verified before the file becomes visible to the import router.
    func downloadIPA(from remote: URL, expectedSHA256: String?) async throws -> URL
}

public extension DeviceTransportPort {
    func downloadIPA(from remote: URL) async throws -> URL {
        try await downloadIPA(from: remote, expectedSHA256: nil)
    }
}

/// Tactile feedback abstraction so SwiftUI features do not import UIKit.
@MainActor
public protocol FeedbackPort: AnyObject {
    func selection()
    func impact()
}

/// Reachability result for LocalDevVPN's RPPairing endpoint. This is a TCP probe,
/// not proof that a particular device is paired or that an install will succeed.
public struct DeviceTunnelProbeResult: Equatable, Sendable {
    public var isReachable: Bool
    public var endpoint: String
    public var detail: String
    public var checkedAt: Date

    public static func connected(endpoint: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: true, endpoint: endpoint, detail: "Tunnel endpoint accepted a TCP connection.", checkedAt: checkedAt)
    }

    public static func unreachable(endpoint: String, reason: String, checkedAt: Date = Date()) -> Self {
        Self(isReachable: false, endpoint: endpoint, detail: reason, checkedAt: checkedAt)
    }

    public init(isReachable: Bool,
                endpoint: String,
                detail: String,
                checkedAt: Date) {
        self.isReachable = isReachable
        self.endpoint = endpoint
        self.detail = detail
        self.checkedAt = checkedAt
    }
}

public enum DeviceTunnelStatus: Equatable, Sendable {
    case unchecked
    case checking
    case connected
    case unavailable
}

public enum DevicePairingStatus: Equatable, Sendable {
    case notPaired
    case starting
    case waitingForConfirmation
    case codeAvailable
    case paired
    case unsupported
    case failed(String)
}

public enum DeveloperModeReadiness: Equatable, Sendable {
    case unverified
    case manualActionRequired
    /// Pairing completed through Apple's on-device flow, which requires Developer Mode.
    case confirmedByPairing
}

public enum DevicePairingEvent: Equatable, Sendable {
    case tunnelCheckStarted
    case tunnelCheckCompleted(DeviceTunnelProbeResult)
    case pairingStarted
    case pairingCodeReceived(String)
    case pairingCompleted
    case pairingFailed(String)
    case pairingCancelled
    case pairingUnsupported
}

public struct DevicePairingSnapshot: Equatable, Sendable {
    public var tunnelStatus: DeviceTunnelStatus = .unchecked
    public var pairingStatus: DevicePairingStatus = .notPaired
    public var developerMode: DeveloperModeReadiness = .unverified
    public var pairingCode: String?
    public var tunnelEndpoint: String?
    public var detail: String?

    public mutating func apply(_ event: DevicePairingEvent) {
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

    public init(tunnelStatus: DeviceTunnelStatus = .unchecked,
                pairingStatus: DevicePairingStatus = .notPaired,
                developerMode: DeveloperModeReadiness = .unverified,
                pairingCode: String? = nil,
                tunnelEndpoint: String? = nil,
                detail: String? = nil) {
        self.tunnelStatus = tunnelStatus
        self.pairingStatus = pairingStatus
        self.developerMode = developerMode
        self.pairingCode = pairingCode
        self.tunnelEndpoint = tunnelEndpoint
        self.detail = detail
    }
}

public enum DevicePairingError: LocalizedError, Equatable, Sendable {
    case unsupportedOS
    case tunnelUnavailable(endpoint: String, reason: String)
    case alreadyPaired
    case pairingAlreadyRunning
    case invalidPairingCode
    case secureStorageFailed(String)

    public var errorDescription: String? {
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
public protocol DevicePairingPort: AnyObject {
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
public protocol DeviceInstallPort: AnyObject {
    /// Build capability only; a real handshake is required before uploading.
    var isTunnelAvailable: Bool { get }
    var isPaired: Bool { get }
    func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws
}

public enum DeliveryAttemptChannel: String, Hashable, Sendable {
    case pairedDevice
    case overTheAir

    public var title: String {
        self == .pairedDevice ? "Paired device" : "iOS install prompt"
    }
}

public enum DeliveryAttemptStatus: String, Hashable, Sendable {
    case preparing
    case devicePending
    case awaitingUserConfirmation
    case transportReported
    case outcomeUnknown

    public var title: String {
        switch self {
        case .preparing: return "Preparing delivery"
        case .devicePending: return "Device result pending"
        case .awaitingUserConfirmation: return "iOS confirmation required"
        case .transportReported: return "Transport completed; verify device"
        case .outcomeUnknown: return "Delivery outcome unknown"
        }
    }
}

public struct DeliveryAttemptSummary: Identifiable, Hashable, Sendable {
    public var id: UUID
    public var createdAt: Date
    public var bundleID: String
    public var version: String
    public var ipaSHA256: String
    public var channel: DeliveryAttemptChannel
    public var status: DeliveryAttemptStatus

    public init(id: UUID,
                createdAt: Date,
                bundleID: String,
                version: String,
                ipaSHA256: String,
                channel: DeliveryAttemptChannel,
                status: DeliveryAttemptStatus) {
        self.id = id
        self.createdAt = createdAt
        self.bundleID = bundleID
        self.version = version
        self.ipaSHA256 = ipaSHA256
        self.channel = channel
        self.status = status
    }
}

/// Lets the UI inspect uncertain device-delivery attempts and record an explicit
/// human check. This never claims to query the operating system's app inventory.
public protocol DeliveryRecoveryPort: AnyObject {
    func unresolvedAttempts() throws -> [DeliveryAttemptSummary]
    func recordDeviceCheck(installed: Bool, attemptID: UUID) throws
}

// MARK: - Dual-Path App Delivery & LAN Transfer

/// Which transport a signed IPA is delivered over. `automatic` prefers the
/// pairing tunnel and falls back to the loopback OTA server when the tunnel is
/// unavailable or fails its pre-flight handshake.
public enum InstallTransportMode: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case automatic
    case pairingTunnel
    case loopbackOTA

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: return "Auto (Tunnel → OTA)"
        case .pairingTunnel: return "Pairing Tunnel Only"
        case .loopbackOTA: return "Local OTA Only"
        }
    }

    public var summary: String {
        switch self {
        case .automatic:
            return "Installs over the pairing tunnel when it is reachable, otherwise falls back to the loopback OTA server."
        case .pairingTunnel:
            return "Installs only over the pairing tunnel. Fails when the tunnel or pairing record is unavailable."
        case .loopbackOTA:
            return "Serves the signed IPA from the loopback OTA server and opens the iOS install prompt."
        }
    }
}

/// One delivery progress sample. `fraction` is clamped to 0...1; `stage` is the
/// human-readable phase the sheet and Live Activity display.
public struct DeliveryProgress: Equatable, Hashable, Sendable {
    public var fraction: Double
    public var stage: String

    public init(fraction: Double, stage: String) {
        self.fraction = max(0, min(1, fraction))
        self.stage = stage
    }
}

/// Outcome of a dual-path delivery. `channel` says which transport actually carried
/// the package; `fellBackFromTunnel` is true when `automatic` mode abandoned the
/// pairing tunnel and used loopback OTA instead.
public struct DeliveryOutcome: Equatable, Hashable, Sendable {
    public var channel: DeliveryAttemptChannel
    public var message: String
    public var fellBackFromTunnel: Bool

    public init(channel: DeliveryAttemptChannel,
                message: String,
                fellBackFromTunnel: Bool) {
        self.channel = channel
        self.message = message
        self.fellBackFromTunnel = fellBackFromTunnel
    }
}

/// Smart delivery coordinator. Implemented by `AppDeliveryCoordinator`, which wraps
/// the pairing-tunnel installer (`DeviceInstallPort`) and the loopback OTA server.
public protocol AppDeliveryPort: AnyObject {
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
public enum LANFileKind: String, Hashable, Sendable {
    case ipa
    case deb
    case dylib
    case p12
    case mobileprovision
    case other
}

/// One file received over LAN. `sha256Hex` is the server-computed digest of the
/// stored bytes; `kind` is the transport filter's classification, not a trust claim.
public struct LANReceivedFile: Identifiable, Hashable, Sendable {
    public var id: String
    public var fileName: String
    public var sizeBytes: Int64
    public var sha256Hex: String
    public var receivedAt: Date
    public var kind: LANFileKind

    public init(id: String,
                fileName: String,
                sizeBytes: Int64,
                sha256Hex: String,
                receivedAt: Date,
                kind: LANFileKind) {
        self.id = id
        self.fileName = fileName
        self.sizeBytes = sizeBytes
        self.sha256Hex = sha256Hex
        self.receivedAt = receivedAt
        self.kind = kind
    }
}

/// QR module matrix, row-major, `true` for a dark module. Rendered by Features with
/// plain SwiftUI rectangles so no CoreImage or UIKit import is needed there.
public struct QRCodeMatrix: Equatable, Hashable, Sendable {
    public var modules: [[Bool]]
    public var version: Int

    public var size: Int { modules.count }

    public init(modules: [[Bool]],
                version: Int) {
        self.modules = modules
        self.version = version
    }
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

// MARK: - Deduplicated Multi-Source Discover Catalog, Guest Sandbox Backup & Tweak Safe-Mode

/// Category pills supported by the unified Discover catalog.
public enum CatalogCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case all
    case utilities
    case social
    case emulators
    case media
    case developer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .utilities: return "Utilities"
        case .social: return "Social"
        case .emulators: return "Emulators"
        case .media: return "Media"
        case .developer: return "Developer"
        }
    }

    public var systemImage: String {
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
public enum CatalogSourceHealthStatus: Codable, Equatable, Hashable, Sendable {
    case healthy(appCount: Int)
    case degraded(reason: String)
    case unreachable(reason: String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }

    public var badgeTitle: String {
        switch self {
        case .healthy(let count): return "\(count) app(s)"
        case .degraded: return "Malformed JSON"
        case .unreachable: return "Unreachable"
        }
    }

    public var diagnostic: String? {
        switch self {
        case .healthy: return nil
        case .degraded(let reason), .unreachable(let reason): return reason
        }
    }
}

/// Health snapshot for one subscribed repository source.
public struct CatalogSourceHealth: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var isEnabled: Bool
    public var lastCheckedAt: Date?
    public var status: CatalogSourceHealthStatus
    /// True when the network refresh failed but the archived feed is being served:
    /// the UI shows a "Saved Copy" badge instead of an error-only source.
    public var isSavedCopy: Bool

    public init(id: String,
                name: String,
                url: String,
                isEnabled: Bool,
                lastCheckedAt: Date? = nil,
                status: CatalogSourceHealthStatus,
                isSavedCopy: Bool = false) {
        self.id = id
        self.name = name
        self.url = url
        self.isEnabled = isEnabled
        self.lastCheckedAt = lastCheckedAt
        self.status = status
        self.isSavedCopy = isSavedCopy
    }
}

/// A source that publishes byte-identical content for a catalog offering.
public struct CatalogOfferingSource: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One downloadable build offered for a `bundleIdentifier` from one or more source feeds.
public struct CatalogAppOffering: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var sourceID: String
    public var sourceName: String
    public var version: String
    public var releaseDate: String
    public var sizeBytes: Int64
    public var downloadURL: String
    public var sha256: String?
    public var releaseNotes: String
    /// Additional sources that publish the exact same SHA-256 bytes.
    public var alternateSources: [CatalogOfferingSource]

    public var allSources: [CatalogOfferingSource] {
        var seen = Set<String>()
        return ([CatalogOfferingSource(id: sourceID, name: sourceName)] + alternateSources)
            .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    public var formattedSize: String {
        guard sizeBytes > 0 else { return "Size unknown" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public init(id: String,
                sourceID: String,
                sourceName: String,
                version: String,
                releaseDate: String,
                sizeBytes: Int64,
                downloadURL: String,
                sha256: String? = nil,
                releaseNotes: String,
                alternateSources: [CatalogOfferingSource] = []) {
        self.id = id
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.version = version
        self.releaseDate = releaseDate
        self.sizeBytes = sizeBytes
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.releaseNotes = releaseNotes
        self.alternateSources = alternateSources
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourceName, version, releaseDate, sizeBytes, downloadURL
        case sha256, releaseNotes, alternateSources
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        sourceID = try values.decode(String.self, forKey: .sourceID)
        sourceName = try values.decode(String.self, forKey: .sourceName)
        version = try values.decode(String.self, forKey: .version)
        releaseDate = try values.decode(String.self, forKey: .releaseDate)
        sizeBytes = try values.decode(Int64.self, forKey: .sizeBytes)
        downloadURL = try values.decode(String.self, forKey: .downloadURL)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        releaseNotes = try values.decode(String.self, forKey: .releaseNotes)
        alternateSources = try values.decodeIfPresent([CatalogOfferingSource].self, forKey: .alternateSources) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(sourceID, forKey: .sourceID)
        try values.encode(sourceName, forKey: .sourceName)
        try values.encode(version, forKey: .version)
        try values.encode(releaseDate, forKey: .releaseDate)
        try values.encode(sizeBytes, forKey: .sizeBytes)
        try values.encode(downloadURL, forKey: .downloadURL)
        try values.encodeIfPresent(sha256, forKey: .sha256)
        try values.encode(releaseNotes, forKey: .releaseNotes)
        try values.encode(alternateSources, forKey: .alternateSources)
    }
}

/// Unified app entry collapsed across all enabled AltStore / ESign / Feather JSON feeds
/// by `bundleIdentifier`, ranked with the highest semantic version as `defaultOffering`.
public struct CatalogAppEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String
    public var developerName: String
    public var subtitle: String
    public var localizedDescription: String
    public var iconURL: String?
    public var tintColorHex: String?
    public var screenshotURLs: [String]
    public var category: CatalogCategory
    /// Sorted from highest semantic version to lowest; ties break deterministically.
    public var offerings: [CatalogAppOffering]

    public var id: String { bundleIdentifier.lowercased() }

    /// Highest semantic version offering across all enabled feeds.
    public var defaultOffering: CatalogAppOffering? { offerings.first }

    /// Number of distinct feeds offering this bundle identifier. Source names can
    /// repeat across independent repositories, so this count is keyed by source ID.
    public var sourceCount: Int {
        Set(offerings.flatMap { $0.allSources.map(\.id) }).count
    }

    /// Distinct source names offering this bundle identifier, preserving rank order.
    public var sourceNames: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for offering in offerings {
            for source in offering.allSources where seen.insert(source.id).inserted {
                ordered.append(source.name)
            }
        }
        return ordered
    }

    public func matches(category filterCategory: CatalogCategory, searchQuery: String) -> Bool {
        if filterCategory != .all && category != filterCategory {
            return false
        }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(trimmed)
            || developerName.localizedCaseInsensitiveContains(trimmed)
            || bundleIdentifier.localizedCaseInsensitiveContains(trimmed)
    }

    public init(bundleIdentifier: String,
                name: String,
                developerName: String,
                subtitle: String,
                localizedDescription: String,
                iconURL: String? = nil,
                tintColorHex: String? = nil,
                screenshotURLs: [String],
                category: CatalogCategory,
                offerings: [CatalogAppOffering]) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.tintColorHex = tintColorHex
        self.screenshotURLs = screenshotURLs
        self.category = category
        self.offerings = offerings
    }
}

/// Snapshot of the deduplicated catalog alongside per-source health badges.
public struct CatalogSnapshot: Equatable, Hashable, Sendable {
    public var entries: [CatalogAppEntry]
    public var sourceHealth: [CatalogSourceHealth]

    public var unhealthySourceCount: Int {
        sourceHealth.filter { $0.isEnabled && !$0.status.isHealthy }.count
    }

    public init(entries: [CatalogAppEntry],
                sourceHealth: [CatalogSourceHealth]) {
        self.entries = entries
        self.sourceHealth = sourceHealth
    }
}

/// Integrity record for one file inside a `.klyxappbackup` archive.
public struct GuestSandboxBackupFileRecord: Codable, Equatable, Hashable, Sendable {
    public var relativePath: String
    public var sizeBytes: Int64
    public var sha256Hex: String

    public init(relativePath: String,
                sizeBytes: Int64,
                sha256Hex: String) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.sha256Hex = sha256Hex
    }
}

/// Portable `backup-manifest.json` written to the root of every `.klyxappbackup` ZIP.
public struct GuestSandboxBackupManifest: Codable, Equatable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int = GuestSandboxBackupManifest.currentFormatVersion
    public var bundleID: String
    public var guestID: String
    public var timestamp: Date
    public var fileCount: Int
    public var files: [GuestSandboxBackupFileRecord]

    public var totalBytes: Int64 {
        files.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    public init(formatVersion: Int = GuestSandboxBackupManifest.currentFormatVersion,
                bundleID: String,
                guestID: String,
                timestamp: Date,
                fileCount: Int,
                files: [GuestSandboxBackupFileRecord]) {
        self.formatVersion = formatVersion
        self.bundleID = bundleID
        self.guestID = guestID
        self.timestamp = timestamp
        self.fileCount = fileCount
        self.files = files
    }
}

/// Outcome returned when restoring a `.klyxappbackup` archive into a guest container.
public struct GuestSandboxRestoreReport: Equatable, Hashable, Sendable {
    public var guestID: String
    public var bundleID: String
    public var restoredFileCount: Int
    public var restoredBytes: Int64
    public var backupTimestamp: Date

    public var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: max(0, restoredBytes), countStyle: .file)
    }

    public init(guestID: String,
                bundleID: String,
                restoredFileCount: Int,
                restoredBytes: Int64,
                backupTimestamp: Date) {
        self.guestID = guestID
        self.bundleID = bundleID
        self.restoredFileCount = restoredFileCount
        self.restoredBytes = restoredBytes
        self.backupTimestamp = backupTimestamp
    }
}

public enum GuestSandboxBackupError: LocalizedError, Equatable, Sendable {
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

    public var errorDescription: String? {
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
public struct TweakCrashGuardRecord: Codable, Equatable, Hashable, Sendable {
    public static let rapidCrashWindowSeconds: TimeInterval = 5.0
    public static let crashLoopThreshold = 2

    public var appIdentifier: String
    public var bundleID: String
    public var displayName: String
    public var hasInjectedTweaks: Bool
    public var tweakSafeModeEnabled: Bool = false
    public var consecutiveRapidCrashCount: Int = 0
    public var activeLaunchStartedAt: Date?
    public var skipTweaksForNextLaunch: Bool = false
    public var lastCrashAt: Date?

    public var promptTitle: String {
        "Safe Mode Available — Launch Without Tweaks"
    }

    public var promptMessage: String {
        "\(displayName) terminated within \(Int(Self.rapidCrashWindowSeconds)) seconds of launch \(consecutiveRapidCrashCount) times in a row while tweaks were active. Launch without tweaks for this session so you can toggle faulty .dylib tweaks off cleanly."
    }

    public init(appIdentifier: String,
                bundleID: String,
                displayName: String,
                hasInjectedTweaks: Bool,
                tweakSafeModeEnabled: Bool = false,
                consecutiveRapidCrashCount: Int = 0,
                activeLaunchStartedAt: Date? = nil,
                skipTweaksForNextLaunch: Bool = false,
                lastCrashAt: Date? = nil) {
        self.appIdentifier = appIdentifier
        self.bundleID = bundleID
        self.displayName = displayName
        self.hasInjectedTweaks = hasInjectedTweaks
        self.tweakSafeModeEnabled = tweakSafeModeEnabled
        self.consecutiveRapidCrashCount = consecutiveRapidCrashCount
        self.activeLaunchStartedAt = activeLaunchStartedAt
        self.skipTweaksForNextLaunch = skipTweaksForNextLaunch
        self.lastCrashAt = lastCrashAt
    }
}

/// Per-guest container sandbox backup & restore port. Implemented by `GuestSandboxBackupService`.
@MainActor
public protocol GuestContainerPort: AnyObject {
    var isWorking: Bool { get }
    var onChange: (() -> Void)? { get set }
    func exportGuestSandbox(guestID: String) async throws -> URL
    @discardableResult
    func restoreGuestSandbox(archiveURL: URL, toGuestID guestID: String) async throws -> GuestSandboxRestoreReport
}

/// Per-app rapid-crash loop detector and Safe-Mode launch coordinator for tweaked apps.
/// Implemented by `TweakCrashGuardService`.
@MainActor
public protocol TweakCrashGuardPort: AnyObject {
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
public protocol RepositoryCatalogPort: AnyObject {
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

/// Two-factor verification channel requested during Apple ID GrandSlam sign-in.
public enum AppleTwoFactorChallenge: String, Codable, Equatable, Sendable {
    case trustedDeviceCode
    case smsCode
}

/// Apple account enrollment policy and Developer Portal provisioning.
/// Implemented by `AppleAccountEnrollmentService`.
@MainActor
public protocol AppleAccountPort: AnyObject {
    var defaultConflictPolicy: CertificateConflictPolicy { get }
    func resolveCertificateConflict(_ context: CertificateConflictContext,
                                    policy: CertificateConflictPolicy?) throws -> CertificateConflictResolution
    func enrollAppleID(
        email: String,
        password: String,
        conflictPolicy: CertificateConflictPolicy?,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String
    ) async throws -> CertificateSummary
}

public extension AppleAccountPort {
    func enrollAppleID(
        email: String,
        password: String,
        conflictPolicy: CertificateConflictPolicy?,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String
    ) async throws -> CertificateSummary {
        throw PortError.invalidCredentialHandoff("Apple ID enrollment is unavailable in this test environment.")
    }
}

/// Imports a bootstrapper handoff bundle through Services/ without exposing disk or
/// keychain operations to Features/.
@MainActor
public protocol CredentialHandoffPort: AnyObject {
    func importCredentials(_ request: CredentialHandoffRequest) async throws -> CredentialHandoffReport
}

/// Certificate lifecycle and signing preferences. Implemented by `CertificateService`.
public protocol CertificatePort: AnyObject {
    var targetUDID: String { get set }
    var compressionLevel: Int { get set }
    var appearanceMode: Int { get set }
    var tunnelAddress: String { get set }
    func certificates() -> [CertificateSummary]
    func selectCertificate(_ id: String)
    func deleteCertificate(_ id: String)
    func refresh() async -> RenewalReport
    /// Mirrors the current certificate into the Keychain store read by the container runtime.
    @discardableResult
    func syncToEngines() -> Bool
}

public extension CertificatePort {
    var targetUDID: String {
        get { "" }
        set { _ = newValue }
    }
    var compressionLevel: Int {
        get { 6 }
        set { _ = newValue }
    }
    var appearanceMode: Int {
        get { 0 }
        set { _ = newValue }
    }
    var tunnelAddress: String {
        get { Klyx.pairingTunnelAddress }
        set { _ = newValue }
    }
    func deleteCertificate(_ id: String) {}
}

/// Live OCSP revocation verification and brief result caching. Implemented by `OCSPChecker`.
@MainActor
public protocol CertificateTrustPort: AnyObject {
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

/// Signed-app library. Implemented by `LibraryService`.
public protocol LibraryPort: AnyObject {
    func apps() -> [SignedAppSummary]
    func remove(_ id: String) throws
}

/// The "look inside" lens on IPAs and provisioning profiles. Implemented by
/// `ProfileLensService`. Pure inspection: no file system, no engine, so both the
/// router and tests can afford it and nothing downstream re-implements it.
public protocol IPAInspecting: AnyObject {
    /// Summarises raw Info.plist bytes; nil when they do not parse.
    func summary(fromInfoPlist data: Data) -> IPAMetadataSummary?
    /// Summarises a .mobileprovision blob; nil when no plist can be peeled out.
    func summary(fromProvisioning blob: Data) -> ProvisioningSummary?
}

/// Structured pre-flight IPA audit combining Mach-O encryption inspection, nested
/// target inventory, and certificate/profile compatibility without exposing disk
/// or engine APIs to Features/.
@MainActor
public protocol IPAPreflightPort: AnyObject {
    func audit(ipa: ReviewedIPA) async throws -> IPAPreflightReport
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

/// Safe Mode: launch bookkeeping plus the user-facing override. Implemented by
/// `SafeModeGuard` in App/ (it spans process lifetime, so it is a singleton).
public protocol SafeModePort: AnyObject {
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

/// Document-picker filter kinds exposed by `DocumentPickerPort` so `App/ScreenFactory.swift`
/// never imports `UniformTypeIdentifiers` or calls `Engines/` `FilePicker` directly.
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

/// Analyses an incoming IPA and produces a routing decision (`RouteDecision`).
/// Implemented by `SmartInstallRoutingService`.
@MainActor
public protocol InstallRoutingPort: AnyObject {
    func evaluate(ipa: URL, requireTunnel: Bool) async throws -> RouteDecision
}

/// Signs and delivers an app package to SpringBoard (new install or in-place upgrade).
/// Implemented by `SpringBoardInstallService`.
@MainActor
public protocol SpringBoardInstallPort: AnyObject {
    func install(signedIPA artifact: SignedIPAArtifact,
                 requireTunnel: Bool,
                 device: DeviceInstallPort?,
                 progress: @escaping (Int, String) -> Void) async throws -> String
}

// MARK: - Privacy Nutrition Label (pre-flight, derived from Info.plist + entitlements)

/// One observed capability. `detail` carries the bundle's own usage-description
/// string when there is one, or a fixed note about where the claim came from
/// (entitlements / background modes) — never invented user data.
public struct PrivacyNutritionEntry: Identifiable, Hashable, Sendable {
    public var key: String
    public var title: String
    public var detail: String
    public var systemImage: String
    /// Where the declaration was found, e.g. "Info.plist", "Entitlements", "UIBackgroundModes".
    public var source: String

    public var id: String { key }

    public init(key: String, title: String, detail: String, systemImage: String, source: String) {
        self.key = key
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.source = source
    }
}

/// Visual permission summary for the Inspector sheet. Built once during the
/// pre-flight audit from the bundle's Info.plist, UIBackgroundModes and (when
/// present) the archived entitlements; unknown capabilities are simply absent.
public struct PrivacyNutritionLabel: Hashable, Sendable {
    public var entries: [PrivacyNutritionEntry]
    public var backgroundModes: [String]

    public static let empty = PrivacyNutritionLabel(entries: [], backgroundModes: [])

    public var isEmpty: Bool { entries.isEmpty && backgroundModes.isEmpty }

    /// Distinct headline areas, de-duplicated for the compact pill row.
    public var headlineTitles: [String] {
        var seen = Set<String>()
        var titles: [String] = []
        for entry in entries where seen.insert(entry.title).inserted {
            titles.append(entry.title)
        }
        return titles
    }

    public init(entries: [PrivacyNutritionEntry], backgroundModes: [String]) {
        self.entries = entries
        self.backgroundModes = backgroundModes
    }
}

// MARK: - Clipboard auto-detect (banner offer)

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

// MARK: - Appearance, signing rules, clipboard, source rules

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

/// Per-app update/pin rules for repository sources. Implemented by `SourceRulesService`.
/// Skipped apps are hidden from update suggestions; pinned apps sort first in the catalog.
@MainActor
public protocol SourceRulesPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func skippedBundleIDs() -> Set<String>
    func pinnedBundleIDs() -> Set<String>
    func setSkipped(_ skipped: Bool, bundleID: String)
    func setPinned(_ pinned: Bool, bundleID: String)
    func resetAll()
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
    func stageState(for stage: PipelineStage) -> PipelineStageState
    func elapsedText(now: Date) -> String
    /// Full plain-text transcript for ShareLink / diagnostics export.
    func logTranscript() -> String
    /// Empties the log console without touching run state.
    func clearLog()
    /// Clears the finished-run presentation state (keeps the log).
    func reset()
}
