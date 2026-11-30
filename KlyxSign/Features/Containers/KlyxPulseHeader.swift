//
//  KlyxPulseHeader.swift
//  KlyxSign/Features/Containers
//
//  The Klyx Pulse telemetry header for the Containers tab: a live waveform driven
//  by the active job's real progress, the selected certificate's expiry countdown,
//  OCSP trust state, the signing engine's readiness, and the LocalDevVPN pairing
//  endpoint. Every value is read from ports — no placeholder telemetry.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct KlyxPulseHeader: View {
    @EnvironmentObject private var deps: DependencyContainer

    private var selectedCertificate: CertificateSummary? {
        deps.certificates.certificates().first(where: \.isSelected) ?? deps.certificates.certificates().first
    }

    private var trustSnapshot: CertificateTrustSnapshot? {
        guard let cert = selectedCertificate else { return nil }
        return deps.certificateTrust.snapshot(for: cert.id)
    }

    private var daysLeft: Int? {
        selectedCertificate?.daysLeft ?? selectedCertificate?.expiresAt.map {
            Calendar.current.dateComponents([.day], from: Date(), to: $0).day ?? 0
        }
    }

    private var tunnelConnected: Bool {
        deps.devicePairing.snapshot.tunnelStatus == .connected
    }

    private var isUnconfigured: Bool {
        selectedCertificate == nil && !tunnelConnected && deps.activeJob == nil
    }

    var body: some View {
        KlyxCard(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                headerRow
                if isUnconfigured {
                    quickStartBody
                } else {
                    HStack(alignment: .center, spacing: 12) {
                        waveform
                        VStack(alignment: .leading, spacing: 6) {
                            certRow
                            engineRow
                            tunnelRow
                        }
                    }
                }
            }
        }
        .animation(KlyxTokens.Motion.smooth, value: isUnconfigured)
    }

    private var quickStartBody: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Quick Start: import a .p12/.mobileprovision or enroll an Apple Account in Settings to unlock one-tap signing and LocalDevVPN delivery.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button {
                    NotificationCenter.default.post(name: .klyxCredentialHandoffRequested, object: nil)
                } label: {
                    Label("Import Credentials", systemImage: "key.horizontal")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    NotificationCenter.default.post(name: .klyxTabRequested, object: KlyxTabID.settings.rawValue)
                } label: {
                    Label("Open Settings", systemImage: "gearshape")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
    }

    // MARK: - Rows

    private var headerRow: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "waveform.path.ecg")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Klyx Pulse")
                    .font(.system(.subheadline, design: .rounded).weight(.bold))
            }
            Spacer()
            KlyxStatusPill(title: enginePulse, systemImage: nil, tint: pulseTint, isLive: deps.activeJob != nil)
        }
    }

    private var certRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.seal")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            if let cert = selectedCertificate {
                let days = daysLeft ?? 0
                Text(cert.nickname)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                KlyxStatusPill(title: days >= 0 ? "\(days)d left" : "expired",
                               systemImage: "calendar",
                               tint: days > 30 ? .positive : (days >= 0 ? .warning : .critical))
            } else {
                Text("No certificate selected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var engineRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "cpu")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(width: 14)
            Text(engineName)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if let ocsp = trustSnapshot {
                KlyxStatusPill(title: ocsp.status.ocspBadge,
                               systemImage: ocsp.status.ocspSymbol,
                               tint: ocsp.status.ocspTint)
            }
        }
    }

    private var tunnelRow: some View {
        HStack(spacing: 6) {
            Image(systemName: tunnelConnected ? "wifi" : "wifi.slash")
                .font(.caption2)
                .foregroundStyle(tunnelConnected ? .green : .secondary)
                .frame(width: 14)
            if tunnelConnected, let endpoint = deps.devicePairing.snapshot.tunnelEndpoint {
                KlyxStatusPill(title: "Tunnel \(endpoint)", systemImage: "iphone.and.arrow.forward", tint: .positive)
            } else {
                Text("LocalDevVPN not paired")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var engineName: String {
        if let job = deps.activeJob {
            return "KlyxSign engine — \(job.title) in flight"
        }
        return deps.signing.isReady ? "KlyxSign engine ready" : "KlyxSign engine — action needed"
    }

    private var enginePulse: String {
        if let job = deps.activeJob {
            return "\(job.title) \(Int(deps.jobProgress * 100))%"
        }
        return deps.signing.isReady ? "READY" : "CHECK"
    }

    private var pulseTint: SemanticColor {
        if deps.activeJob != nil { return .positive }
        return deps.signing.isReady ? .neutral : .warning
    }

    // MARK: - Waveform

    private var waveform: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate
            let intensity = waveformIntensity
            Canvas { canvas, size in
                let bars = 28
                let width = size.width / CGFloat(bars)
                for index in 0..<bars {
                    let x = (CGFloat(index) + 0.5) * width
                    let wave = Double(index) * 0.45 + phase * (intensity > 0.05 ? 6.5 : 1.6)
                    let carrier = sin(wave) * 0.6 + sin(wave * 2.7 + 1.3) * 0.4
                    let envelope = 0.25 + 0.75 * intensity
                    let half = max(2.5, (CGFloat(carrier) * 0.5 + 0.5) * envelope * (size.height / 2))
                    let rect = CGRect(x: x - width * 0.32,
                                      y: size.height / 2 - half,
                                      width: width * 0.64,
                                      height: half * 2)
                    canvas.fill(Path(roundedRect: rect, cornerRadius: width * 0.32),
                                with: .color(Color.accentColor.opacity(0.55 + 0.45 * envelope)))
                }
            }
        }
        .frame(width: 96, height: 74)
        .accessibilityLabel("Job activity waveform")
    }

    /// 0 while idle (gentle carrier), 1 while a job saturates the engine.
    private var waveformIntensity: Double {
        guard deps.activeJob != nil else { return 0.12 }
        return min(1, max(0.28, deps.jobProgress))
    }
}

private extension OCSPCertificateStatus {
    var ocspBadge: String {
        switch self {
        case .valid: return "OCSP Verified"
        case .revoked: return "OCSP Revoked"
        case .expired: return "OCSP Expired"
        case .unknown: return "OCSP Unknown"
        }
    }

    var ocspSymbol: String {
        switch self {
        case .valid: return "checkmark.seal.fill"
        case .revoked, .expired: return "xmark.seal.fill"
        case .unknown: return "questionmark.seal"
        }
    }

    var ocspTint: SemanticColor {
        switch self {
        case .valid: return .positive
        case .revoked, .expired: return .critical
        case .unknown: return .warning
        }
    }
}
