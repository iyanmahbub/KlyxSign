//
//  EngineCertificatesScreen.swift
//  KlyxSign/Features/Certificates
//
//  Certificate status header (live OCSP revocation checks, Trust Status Pills,
//  and Expiry Countdown Pills) plus the embedded certificate manager screen.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct EngineCertificatesView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var syncing = false
    @State private var showingHandoff = false
    @State private var error: String?

    var body: some View {
        // No NavigationStack of its own: the parent navigation stack owns the bar.
        VStack(spacing: 0) {
            statusBar
            deps.screens.certificatesScreen()
        }
        .navigationTitle("Certificates")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await deps.certificateTrust.refreshIfNeeded()
        }
        .alert("Certificate action failed",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
        .sheet(isPresented: $showingHandoff) {
            CredentialHandoffView().environmentObject(deps)
        }
    }

    private var certificates: [CertificateSummary] { deps.certificates.certificates() }
    private var mirrored: Bool { certificates.contains(where: \.isMirroredToEngines) }

    private var statusBar: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: mirrored ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle((mirrored ? SemanticColor.positive : .warning).color)

                Text(mirrored
                     ? "Container engine has a signing certificate"
                     : "Container engine has no certificate")
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                Button {
                    Task {
                        _ = await deps.certificateTrust.checkAllCertificates(forceRefresh: true)
                    }
                } label: {
                    if deps.certificateTrust.isChecking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Check OCSP")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Check Revocation Now")
                .disabled(deps.certificateTrust.isChecking || certificates.isEmpty)

                Button(syncing ? "…" : "Sync") {
                    syncing = true
                    let ok = deps.certificates.syncToEngines()
                    syncing = false
                    if !ok { error = "The engines could not be given the current certificate." }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize(horizontal: true, vertical: false)
                .lineLimit(1)
                .disabled(syncing || certificates.isEmpty)
            }

            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let current = deps.certificates.certificates()
                    .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
                if !current.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(current) { certificate in
                                CertificateTrustSummaryCard(
                                    certificate: certificate,
                                    now: timeline.date
                                ) {
                                    deps.certificates.selectCertificate(certificate.id)
                                }
                            }
                        }
                    }
                }
            }

            Button { showingHandoff = true } label: {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill")
                        .font(.title3)
                        .foregroundStyle(SemanticColor.neutral.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import Existing Signing Credentials")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Choose a matching .p12 and .mobileprovision from Files")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(11)
                .background(.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.quaternary, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial)
    }
}

private struct CertificateTrustSummaryCard: View {
    let certificate: CertificateSummary
    let now: Date
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: certificate.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(certificate.isSelected ? Color.accentColor : .secondary)
                    Text(certificate.nickname)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 5) {
                    TrustStatusPill(status: certificate.trustStatus)
                    if let expiresAt = certificate.expiresAt {
                        ExpiryCountdownPill(expiresAt: expiresAt, now: now)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.background.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(certificate.isSelected ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.2),
                            lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}
