//
//  RuntimeQuickActions.swift
//  KlyxSign/Features/Containers
//
//  The three thumb-zone quick actions for the Containers tab (Import IPA,
//  LAN Upload, Scan QR). When the signing engine has no identity yet, the row
//  morphs into a guided two-button onboarding card — the fastest honest path
//  to a first signed install.
//
//  Every action posts a notification that the App layer routes; nothing here
//  performs file, network, or engine work.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

extension Notification.Name {
    /// object: String — raw value of `KlyxTabID` asking the host shell to switch tabs.
    static let klyxTabRequested = Notification.Name("com.klyxsign.app.tabRequested")
    /// object: nil — asks the host shell to present the credential handoff flow.
    static let klyxCredentialHandoffRequested = Notification.Name("com.klyxsign.app.credentialHandoffRequested")
    /// object: String — raw scanned/entered code; the host routes it
    /// (`klyxsign://` links, https .ipa URLs, repo feeds, github: shorthand).
    static let klyxCodeScanned = Notification.Name("com.klyxsign.app.codeScanned")
}

/// Which tab a feature wants the host to show.
enum KlyxRequestedTab: String {
    case discover, containers, sources, settings
}

struct RuntimeQuickActions: View {
    @EnvironmentObject private var deps: DependencyContainer
    let onImportIPA: () -> Void
    let onScanQR: () -> Void

    private var hasIdentity: Bool { deps.signing.isReady }

    var body: some View {
        if hasIdentity {
            actionRow
        } else {
            onboardingCard
        }
    }

    // MARK: - Quick action row

    private var actionRow: some View {
        HStack(spacing: 10) {
            tile(title: "Import IPA", systemImage: "doc.badge.arrow.up", tint: .accent) {
                onImportIPA()
            }
            tile(title: "LAN Upload", systemImage: "network", tint: .ocean) {
                NotificationCenter.default.post(name: .klyxTabRequested,
                                               object: KlyxRequestedTab.sources.rawValue)
            }
            tile(title: "Scan QR", systemImage: "qrcode.viewfinder", tint: .violet) {
                onScanQR()
            }
        }
    }

    private enum TileTint {
        case accent, ocean, violet
    }

    private func tile(title: String, systemImage: String, tint: TileTint,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(color(for: tint))
                    .frame(height: 34)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .klyxGlassCard(cornerRadius: 16)
        }
        .buttonStyle(.plain)
        .accessibilityHint(hint(for: title))
    }

    private func color(for tint: TileTint) -> Color {
        switch tint {
        case .accent: return .accentColor
        case .ocean: return Color(hex: "#38BDF8")
        case .violet: return Color(hex: "#C084FC")
        }
    }

    private func hint(for title: String) -> String {
        switch title {
        case "Import IPA": return "Pick an app archive from Files to review and install"
        case "LAN Upload": return "Open the LAN uploader to receive apps from a browser"
        default: return "Scan a QR code with an app link or source"
        }
    }

    // MARK: - Guided onboarding (morphed state)

    private var onboardingCard: some View {
        KlyxGlassContainer(spacing: 14) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "signature")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 54, height: 54)
                        .background(LinearGradient(colors: [Color(hex: "#F43F5E"), Color(hex: "#BE123D")],
                                                   startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Finish setting up your identity")
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(deps.signing.readinessNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                HStack(spacing: 10) {
                    Button {
                        NotificationCenter.default.post(name: .klyxCredentialHandoffRequested, object: nil)
                    } label: {
                        Label("Import Identity", systemImage: "key.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        NotificationCenter.default.post(name: .klyxTabRequested,
                                                       object: KlyxRequestedTab.settings.rawValue)
                    } label: {
                        Label("Signing Setup", systemImage: "gearshape.2")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
            .padding(14)
            .klyxGlassCard(cornerRadius: 18)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Signing setup required")
    }
}
