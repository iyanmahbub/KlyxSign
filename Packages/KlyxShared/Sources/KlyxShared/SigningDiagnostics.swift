//
//  SigningDiagnostics.swift
//  KlyxShared
//
//  Stable, privacy-conscious explanations and recovery actions for IPA review.
//  The planner is deterministic and Foundation-only; Features render its DTOs and
//  execute actions through their existing ports.
//

import Foundation

/// How strongly an IPA review should block or caution the user.
public enum SigningDiagnosticSeverity: String, Codable, Hashable, Sendable {
    case information
    case warning
    case blocker
}

/// One recovery operation that the review and pipeline surfaces can perform.
public enum SigningDiagnosticAction: String, Codable, Hashable, Identifiable, Sendable {
    case retry
    case inspectAgain
    case chooseIdentity
    case changeTransport
    case openAppleAccountSettings
    case stripExtensions
    case stripWatchApp
    case stripAppGroups

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .retry: return "Retry this step"
        case .inspectAgain: return "Inspect the IPA again"
        case .chooseIdentity: return "Review signing identity"
        case .changeTransport: return "Review delivery transport"
        case .openAppleAccountSettings: return "Check Anisette settings"
        case .stripExtensions: return "Sign without extensions"
        case .stripWatchApp: return "Sign without Watch app"
        case .stripAppGroups: return "Strip App Groups"
        }
    }

    public var systemImage: String {
        switch self {
        case .retry: return "arrow.clockwise"
        case .inspectAgain: return "viewfinder"
        case .chooseIdentity: return "person.badge.key"
        case .changeTransport: return "antenna.radiowaves.left.and.right"
        case .openAppleAccountSettings: return "server.rack"
        case .stripExtensions, .stripWatchApp, .stripAppGroups: return "scissors"
        }
    }
}

/// Render-ready explanation without engine errors, filesystem access or secrets.
public struct SigningDiagnostic: Equatable, Hashable, Sendable {
    public var severity: SigningDiagnosticSeverity
    public var title: String
    public var explanation: String
    public var action: SigningDiagnosticAction?

    public init(severity: SigningDiagnosticSeverity,
                title: String,
                explanation: String,
                action: SigningDiagnosticAction? = nil) {
        self.severity = severity
        self.title = title
        self.explanation = explanation
        self.action = action
    }
}

/// Maps known signing failures to safe next steps. Unknown failures remain retryable,
/// but the user's technical details are not copied into this shared presentation DTO.
public enum SigningDiagnosticPlanner {

    public static func diagnose(_ error: SigningRecoveryError) -> SigningDiagnostic {
        switch error {
        case .encryptedBinary, .encryptedBinaryWithDetails:
            return SigningDiagnostic(
                severity: .blocker,
                title: "This binary is FairPlay-encrypted",
                explanation: "A signing identity cannot decrypt App Store encryption. Obtain an authorized, decrypted IPA before retrying.")
        case .unsupportedAppExtensions:
            return SigningDiagnostic(
                severity: .warning,
                title: "Nested extensions need a compatible profile",
                explanation: "The extension targets cannot be signed with this profile. Strip them from the private working copy; the imported IPA stays untouched.",
                action: .stripExtensions)
        case .unsupportedWatchApps:
            return SigningDiagnostic(
                severity: .warning,
                title: "The Watch companion cannot be signed here",
                explanation: "Remove the Watch app from the private working copy, or choose a signing workflow that supports its separate target.",
                action: .stripWatchApp)
        case .missingAppGroups:
            return SigningDiagnostic(
                severity: .warning,
                title: "The profile does not grant these App Groups",
                explanation: "You can use a profile that grants the listed groups, or strip the App Groups entitlement from this working copy. Shared data may stop syncing.",
                action: .stripAppGroups)
        }
    }

    public static func diagnose(message: String) -> SigningDiagnostic {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        if lower.contains("fairplay") || lower.contains("cryptid") || lower.contains("encrypted binary") {
            return SigningDiagnostic(
                severity: .blocker,
                title: "This binary is FairPlay-encrypted",
                explanation: "A signing identity cannot decrypt App Store encryption. Obtain an authorized, decrypted IPA before retrying.")
        }
        if lower.contains("app group") || lower.contains("application-groups") {
            return SigningDiagnostic(
                severity: .warning,
                title: "App Group entitlements do not match",
                explanation: "Review the profile grants or strip the App Groups entitlement from a private working copy.",
                action: .stripAppGroups)
        }
        if lower.contains("watch app") || lower.contains("watch/") {
            return SigningDiagnostic(
                severity: .warning,
                title: "The Watch companion needs a separate signing path",
                explanation: "This route cannot provision the embedded Watch app. Strip it from a private working copy or use a compatible workflow.",
                action: .stripWatchApp)
        }
        if lower.contains("extension") || lower.contains(".appex") || lower.contains("plug-ins") {
            return SigningDiagnostic(
                severity: .warning,
                title: "An embedded extension could not be signed",
                explanation: "Check that the profile covers each extension identifier, or strip extensions from the private working copy.",
                action: .stripExtensions)
        }
        if lower.contains("anisette") || lower.contains("grandslam") || lower.contains("grand slam")
            || lower.contains("apple id") || lower.contains("developer services") {
            return SigningDiagnostic(
                severity: .warning,
                title: "Apple Account authentication needs attention",
                explanation: "Check the network and Anisette source health in Settings, then sign in again. KlyxSign does not store your Apple ID password.",
                action: .openAppleAccountSettings)
        }
        if lower.contains("certificate") || lower.contains("provisioning profile")
            || lower.contains("bundle id") || lower.contains("bundle identifier")
            || lower.contains("identity selection") || lower.contains("udid") {
            return SigningDiagnostic(
                severity: .warning,
                title: "Check the signing identity and profile",
                explanation: "Confirm the selected certificate, profile, bundle identifier and target-device UDID are compatible, then rerun preflight.",
                action: .chooseIdentity)
        }
        if lower.contains("tunnel") || lower.contains("transport") || lower.contains("ota")
            || lower.contains("device install") || lower.contains("network") || lower.contains("timed out") {
            return SigningDiagnostic(
                severity: .warning,
                title: "The delivery path did not complete",
                explanation: "Check device reachability, then choose a supported alternate transport or retry when the network is stable.",
                action: .changeTransport)
        }
        if lower.contains("ipa changed") || lower.contains("changed after review") || lower.contains("changed after inspection") {
            return SigningDiagnostic(
                severity: .warning,
                title: "The reviewed IPA has changed",
                explanation: "Inspect the current file again so the signing attempt uses the exact bytes shown in preflight.",
                action: .inspectAgain)
        }

        return SigningDiagnostic(
            severity: .warning,
            title: "KlyxSign could not finish this step",
            explanation: text.isEmpty
                ? "Review the engine log for the failing stage, then retry or share diagnostics."
                : "Review the technical detail below. If the cause is temporary, retrying is safe; the original IPA is never modified.",
            action: .retry)
    }
}

/// Shared validation for app bundle identifiers entered by a user when cloning an IPA.
public enum BundleIdentifierRules {
    private static let allowedCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")

    public static func isValid(_ raw: String) -> Bool {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.count <= 255 else { return false }
        let components = value.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count >= 2 else { return false }
        return components.allSatisfy { component in
            !component.isEmpty
                && component.unicodeScalars.allSatisfy { allowedCharacters.contains($0) }
        }
    }
}
