//
//  StatusPill.swift
//  KlyxDesignSystem
//
//  Presentational status pills (green / amber / red / neutral) for audit cards,
//  live OCSP revocation trust verdicts, and expiry countdowns.
//

import Foundation
import KlyxShared
import SwiftUI

public struct StatusPill: View {
    public let title: String
    public var systemImage: String?
    public let tint: SemanticColor
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(title: String, systemImage: String? = nil, tint: SemanticColor) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: KlyxTokens.Spacing.xSmall) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, KlyxTokens.Spacing.xSmall)
        .foregroundStyle(tint.color)
        .background(tint.color.opacity(0.14), in: Capsule())
    }
}

/// Live OCSP revocation / validity badge (`Valid`, `Revoked`, `Expired`, `Unverified`).
public struct TrustStatusPill: View {
    public let status: OCSPCertificateStatus

    public init(status: OCSPCertificateStatus) {
        self.status = status
    }

    public var body: some View {
        StatusPill(
            title: status.pillTitle,
            systemImage: status.systemImage,
            tint: tint
        )
    }

    private var tint: SemanticColor {
        switch status {
        case .valid: return .positive
        case .revoked, .expired: return .critical
        case .unknown: return .neutral
        }
    }
}

/// Human-readable expiry countdown pill (`6d 14h left` in green, `18h left` in amber
/// when `< 24h`, `Expired` in red).
public struct ExpiryCountdownPill: View {
    public let countdown: ExpiryCountdown

    public init(countdown: ExpiryCountdown) {
        self.countdown = countdown
    }

    public init(expiresAt: Date, now: Date = Date()) {
        self.countdown = ExpiryCountdown.evaluate(until: expiresAt, now: now)
    }

    public var body: some View {
        StatusPill(
            title: countdown.text,
            systemImage: iconName,
            tint: tint
        )
    }

    private var iconName: String {
        switch countdown.urgency {
        case .healthy: return "clock"
        case .expiringSoon: return "exclamationmark.triangle.fill"
        case .expired: return "xmark.octagon.fill"
        }
    }

    private var tint: SemanticColor {
        switch countdown.urgency {
        case .healthy: return .positive
        case .expiringSoon: return .warning
        case .expired: return .critical
        }
    }
}

/// Monospaced telemetry pill (`OCSP Verified`, `214d left`, `Tunnel 10.7.0.1`,
/// `Saved Copy`). Uses `.monospacedDigit()` so live counters never jitter.
public struct KlyxStatusPill: View {
    public let title: String
    public var systemImage: String?
    public let tint: SemanticColor
    public var isLive: Bool

    public init(title: String, systemImage: String? = nil, tint: SemanticColor, isLive: Bool = false) {
        self.title = title
        self.systemImage = systemImage
        self.tint = tint
        self.isLive = isLive
    }

    public var body: some View {
        HStack(spacing: 5) {
            if isLive {
                Circle()
                    .fill(tint.color)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
            }
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .bold))
            }
            Text(title)
                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .foregroundStyle(tint.color)
        .background(tint.color.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(tint.color.opacity(0.35), lineWidth: 0.75))
    }
}

/// Circular expiry ring for Home Screen apps (`214d left` sits in the middle).
/// `fraction` is 1 at signing time and drains toward 0 as the provisioning profile
/// approaches expiry; both are computed from the same `Date` pair.
public struct KlyxExpiryRing: View {
    public let fraction: Double
    public let centerText: String
    public let urgency: ExpiryUrgency

    public init(fraction: Double, centerText: String, urgency: ExpiryUrgency) {
        self.fraction = min(max(fraction, 0), 1)
        self.centerText = centerText
        self.urgency = urgency
    }

    public var body: some View {
        ZStack {
            Circle()
                .stroke(lineWidth: 3.5)
                .foregroundStyle(.quaternary)
            Circle()
                .trim(from: 0, to: fraction)
                .stroke(tint.color, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.4), value: fraction)
            Text(centerText)
                .font(.system(.caption2, design: .rounded).weight(.bold))
                .monospacedDigit()
                .foregroundStyle(tint.color)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(width: 44, height: 44)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Expires in \(centerText)")
    }

    private var tint: SemanticColor {
        switch urgency {
        case .healthy: return .positive
        case .expiringSoon: return .warning
        case .expired: return .critical
        }
    }
}
