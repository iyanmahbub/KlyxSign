//
//  SigningPorts.swift
//  KlyxShared
//
//  Signing and identity contracts: Certificate summaries, IPA inspection/preflight reports, signing requests, and signing ports.
//  Public declarations retain the source-compatible KlyxShared contract.
//

// swiftlint:disable file_length
import Foundation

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
        case .stripAppExtensions: return "Sign Without Extensions"
        case .stripWatchApp: return "Sign Without Watch App"
        case .stripAppGroups: return "Strip App Groups"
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
    case encryptedBinaryWithDetails(path: String, bundleID: String, executableName: String, cryptIDs: [UInt32])
    case unsupportedAppExtensions([String])
    case unsupportedWatchApps([String])
    case missingAppGroups([String])

    public var recoveryAction: SigningOverrideAction? {
        switch self {
        case .encryptedBinary, .encryptedBinaryWithDetails: return nil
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
        case .encryptedBinaryWithDetails(let path, let bundleID, let executableName, let cryptIDs):
            let ids = cryptIDs.map(String.init).joined(separator: ", ")
            return "\(executableName) is FairPlay-encrypted (cryptid \(ids)) and cannot be re-signed or launched on stock iOS devices. Path: \(path); bundle ID: \(bundleID)."
        case .unsupportedAppExtensions(let items):
            return "This IPA embeds app extensions (\(items.joined(separator: ", "))) that cannot be provisioned with one profile. Use Sign Without Extensions to strip them from the working copy."
        case .unsupportedWatchApps(let items):
            return "This IPA embeds a Watch app (\(items.joined(separator: ", "))) that cannot be provisioned with one profile. Use Sign Without Watch App to strip it from the working copy."
        case .missingAppGroups(let groups):
            return "The active profile does not grant App Groups (\(groups.joined(separator: ", "))). Use Strip App Groups (shared container data will not sync)."
        }
    }
}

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
    /// Optional new identifier used for a side-by-side clone. The source identifier
    /// remains `expectedBundleID` so the inspected input is still integrity checked.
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

/// Result of creating a private single-architecture IPA copy. The source archive
/// is never changed; a generated copy must still pass preflight and signing review.
public struct IPAThinningReport: Equatable, Sendable {
    public var outputURL: URL
    public var architecture: String
    public var changedBinaryCount: Int
    public var removedArchitectures: [String]
    public var inputBytes: Int64
    public var outputBytes: Int64

    public var savedBytes: Int64 { max(0, inputBytes - outputBytes) }

    public init(outputURL: URL,
                architecture: String,
                changedBinaryCount: Int,
                removedArchitectures: [String],
                inputBytes: Int64,
                outputBytes: Int64) {
        self.outputURL = outputURL
        self.architecture = architecture
        self.changedBinaryCount = changedBinaryCount
        self.removedArchitectures = removedArchitectures
        self.inputBytes = inputBytes
        self.outputBytes = outputBytes
    }
}

public enum IPAThinningError: LocalizedError, Equatable, Sendable {
    case invalidArchitecture
    case architectureUnavailable(path: String, requested: String, found: [String])
    case malformedUniversalBinary(path: String)
    case malformedMachOBinary(path: String)
    case noMachOBinaries

    public var errorDescription: String? {
        switch self {
        case .invalidArchitecture:
            return "Choose one of the architectures reported by IPA X-Ray."
        case .architectureUnavailable(let path, let requested, let found):
            let available = found.isEmpty ? "none detected" : found.joined(separator: ", ")
            return "Cannot thin \(path) to \(requested); it contains \(available). No output was published."
        case .malformedUniversalBinary(let path):
            return "The universal Mach-O binary at \(path) has an invalid slice table. No output was published."
        case .malformedMachOBinary(let path):
            return "The Mach-O binary at \(path) has an unreadable header or slice table. No output was published."
        case .noMachOBinaries:
            return "No readable Mach-O binaries were found in this IPA. No output was published."
        }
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

/// Produces a separately staged, single-architecture IPA for a reviewed input.
/// Implementations are actors so archive and Mach-O disk operations stay isolated.
public protocol IPAThinningPort: AnyObject, Sendable {
    func thin(input: ReviewedIPA, retaining architecture: String) async throws -> IPAThinningReport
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
