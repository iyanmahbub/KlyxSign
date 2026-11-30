//
//  IPAPreflightAuditCard.swift
//  KlyxSign/Features/Library
//
//  Pre-Flight IPA Audit card shown before signing or registering a guest.
//  Strict Foundation + SwiftUI only; consumes `IPAPreflightReport` and
//  `SigningOverrides` DTOs from KlyxShared's signing contracts.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct IPAPreflightAuditCard: View {
    let report: IPAPreflightReport
    let deviceRoute: Bool
    let running: Bool
    let signingReady: Bool
    @Binding var overrides: SigningOverrides
    let onOneTapRetry: (SigningOverrideAction) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            Divider()
            encryptionRow
            metadataRows
            if !report.privacy.isEmpty {
                Divider()
                privacyNutritionSection
            }
            Divider()
            nestedTargetsSection
            if deviceRoute {
                Divider()
                compatibilitySection
            }
            if deviceRoute && report.isSignable && !report.suggestedOverrides.isEmpty {
                Divider()
                overridesSection
            }
        }
        .padding(.vertical, 4)
    }

    private var headerRow: some View {
        HStack {
            Label("IPA X-Ray · Preflight", systemImage: "checklist.checked")
                .font(.subheadline.weight(.semibold))
            Spacer()
            StatusPill(
                title: overallLabel,
                systemImage: overallSymbol,
                tint: tint(for: effectiveOverallStatus)
            )
        }
    }

    private var encryptionRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Binary encryption")
                    .font(.subheadline)
                Spacer()
                StatusPill(
                    title: report.encryption.isEncrypted ? "Encrypted" : "Decrypted",
                    systemImage: report.encryption.isEncrypted ? "lock.slash.fill" : "checkmark.shield",
                    tint: tint(for: report.encryption.status)
                )
            }
            Text(report.encryption.detail)
                .font(.caption)
                .foregroundStyle(report.encryption.isEncrypted ? SemanticColor.critical.color : .secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var metadataRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            auditValueRow(
                label: "Architectures",
                value: report.architectures.isEmpty ? "Unknown" : report.architectures.joined(separator: ", ")
            )
            auditValueRow(
                label: "Minimum iOS",
                value: report.minimumOS.isEmpty ? "Not declared" : "iOS \(report.minimumOS)+"
            )
            auditValueRow(
                label: "Package size",
                value: report.formattedPackageSize
            )
        }
    }

    private var privacyNutritionSection: some View {
        let label = report.privacy
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Privacy Nutrition Label")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(label.entries.count) signal\(label.entries.count == 1 ? "" : "s")")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            ForEach(label.entries) { entry in
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: entry.systemImage)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.title)
                            .font(.caption.weight(.medium))
                        Text(entry.detail)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Text(entry.source)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                }
            }
            if !label.backgroundModes.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "moon.fill")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text("Background: \(label.backgroundModes.joined(separator: ", "))")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityLabel("Declares background modes: \(label.backgroundModes.joined(separator: ", "))")
            }
        }
    }

    private var nestedTargetsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nested targets & entitlements")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            nestedRow(
                title: "App Extensions (.appex)",
                items: report.nestedTargets.appExtensions,
                stripped: overrides.stripAppExtensions
            )
            nestedRow(
                title: "Watch App (Watch/)",
                items: report.nestedTargets.watchApps,
                stripped: overrides.stripWatchApp
            )
            nestedRow(
                title: "App Groups",
                items: report.nestedTargets.appGroups,
                stripped: overrides.stripAppGroups,
                isMissingWarning: !report.certificateCompatibility.missingAppGroups.isEmpty
                    || !report.certificateCompatibility.hasSelectedCertificate
            )
        }
    }

    private var compatibilitySection: some View {
        let compat = report.certificateCompatibility
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Certificate & profile")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                StatusPill(
                    title: compatibilityLabel(compat),
                    systemImage: compatibilitySymbol(compat),
                    tint: tint(for: effectiveCompatibilityStatus(compat))
                )
            }

            if let nickname = compat.certificateNickname {
                auditValueRow(label: "Identity", value: nickname)
            }
            if let profileName = compat.profileName {
                auditValueRow(label: "Profile", value: profileName)
            }

            if compat.hasSelectedCertificate {
                checkPillRow(title: "Bundle ID", ok: compat.bundleIDMatches)
                checkPillRow(title: "Device UDID", ok: compat.deviceUDIDIncluded)

                if let expiresAt = compat.expiresAt {
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        HStack {
                            Text("Expiration")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            ExpiryCountdownPill(expiresAt: expiresAt, now: context.date)
                        }
                    }
                }

                if report.nestedTargets.hasAppGroups {
                    let missing = compat.missingAppGroups
                    HStack {
                        Text("App Groups grant")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if missing.isEmpty {
                            StatusPill(title: "Granted", systemImage: "checkmark", tint: .positive)
                        } else if overrides.stripAppGroups {
                            StatusPill(title: "Will strip", systemImage: "scissors", tint: .warning)
                        } else {
                            StatusPill(
                                title: "\(missing.count) missing",
                                systemImage: "exclamationmark.triangle",
                                tint: .warning
                            )
                        }
                    }
                }
            }

            ForEach(compat.issues, id: \.self) { issue in
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(SemanticColor.warning.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var overridesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("One-tap working-copy remediation")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            Text("Each pill applies the fix and immediately retries signing. Changes affect only a temporary working copy; the imported IPA stays untouched.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !signingReady {
                Label("Select a signing identity to use one-tap remediation.",
                      systemImage: "person.badge.key")
                    .font(.caption2)
                    .foregroundStyle(SemanticColor.warning.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            ForEach(report.suggestedOverrides) { action in
                VStack(alignment: .leading, spacing: 5) {
                    Button {
                        if overrides.contains(action) {
                            setOverride(action, enabled: false)
                        } else {
                            onOneTapRetry(action)
                        }
                    } label: {
                        Label(action.buttonTitle,
                              systemImage: overrides.contains(action) ? "checkmark.circle.fill" : "scissors")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(overrides.contains(action)
                                             ? SemanticColor.positive.color : Color.accentColor)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                (overrides.contains(action)
                                 ? SemanticColor.positive.color.opacity(0.12)
                                 : Color.accentColor.opacity(0.12)),
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .stroke((overrides.contains(action)
                                             ? SemanticColor.positive.color.opacity(0.32)
                                             : Color.accentColor.opacity(0.32)), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .disabled(running || (!overrides.contains(action) && !signingReady))
                    .accessibilityHint(overrides.contains(action)
                                       ? "Removes this override from the current attempt"
                                       : "Applies this fix to a working copy and retries signing")

                    Text(action.warningNote)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(8)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func setOverride(_ action: SigningOverrideAction, enabled: Bool) {
        switch action {
        case .stripAppExtensions: overrides.stripAppExtensions = enabled
        case .stripWatchApp: overrides.stripWatchApp = enabled
        case .stripAppGroups: overrides.stripAppGroups = enabled
        }
    }

    private func auditValueRow(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .font(.caption.monospaced())
                .lineLimit(1)
        }
    }

    private func checkPillRow(title: String, ok: Bool) -> some View {
        HStack {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            StatusPill(
                title: ok ? "Matched" : "Mismatch",
                systemImage: ok ? "checkmark" : "xmark",
                tint: ok ? .positive : .critical
            )
        }
    }

    private func nestedRow(title: String,
                           items: [String],
                           stripped: Bool,
                           isMissingWarning: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if items.isEmpty {
                    StatusPill(title: "None", systemImage: "checkmark", tint: .positive)
                } else if stripped {
                    StatusPill(title: "Strip (\(items.count))", systemImage: "scissors", tint: .warning)
                } else if isMissingWarning {
                    StatusPill(
                        title: "\(items.count) found",
                        systemImage: "exclamationmark.triangle",
                        tint: .warning
                    )
                } else {
                    StatusPill(title: "\(items.count) granted", systemImage: "checkmark", tint: .positive)
                }
            }
            if !items.isEmpty {
                Text(items.joined(separator: ", "))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
    }

    private var effectiveOverallStatus: PreflightStatus {
        if report.encryption.isEncrypted { return .blocker }
        if !deviceRoute { return .pass }
        let compatStatus = effectiveCompatibilityStatus(report.certificateCompatibility)
        if compatStatus == .blocker { return .blocker }
        let hasUnstrippedExtensions = report.nestedTargets.hasAppExtensions && !overrides.stripAppExtensions
        let hasUnstrippedWatch = report.nestedTargets.hasWatchApps && !overrides.stripWatchApp
        if hasUnstrippedExtensions || hasUnstrippedWatch || compatStatus == .warning {
            return .warning
        }
        return .pass
    }

    private func effectiveCompatibilityStatus(_ compat: CertificateCompatibilityReport) -> PreflightStatus {
        guard compat.hasSelectedCertificate else { return .warning }
        if compat.isExpired || !compat.bundleIDMatches || !compat.deviceUDIDIncluded {
            return .blocker
        }
        if !compat.missingAppGroups.isEmpty && !overrides.stripAppGroups {
            return .warning
        }
        return .pass
    }

    private var overallLabel: String {
        switch effectiveOverallStatus {
        case .pass: return "Ready"
        case .warning: return "Review"
        case .blocker: return "Blocked"
        }
    }

    private var overallSymbol: String {
        switch effectiveOverallStatus {
        case .pass: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocker: return "xmark.octagon.fill"
        }
    }

    private func compatibilityLabel(_ compat: CertificateCompatibilityReport) -> String {
        if !compat.hasSelectedCertificate { return "None selected" }
        switch effectiveCompatibilityStatus(compat) {
        case .pass: return "Compatible"
        case .warning: return "Needs override"
        case .blocker: return "Incompatible"
        }
    }

    private func compatibilitySymbol(_ compat: CertificateCompatibilityReport) -> String {
        switch effectiveCompatibilityStatus(compat) {
        case .pass: return "checkmark.seal.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocker: return "xmark.seal.fill"
        }
    }

    private func tint(for status: PreflightStatus) -> SemanticColor {
        switch status {
        case .pass: return .positive
        case .warning: return .warning
        case .blocker: return .critical
        }
    }
}
