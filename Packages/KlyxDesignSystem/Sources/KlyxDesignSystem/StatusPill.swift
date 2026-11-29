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
                .lineLimit(1)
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
