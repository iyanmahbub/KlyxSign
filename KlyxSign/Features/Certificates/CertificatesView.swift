//
//  CertificatesView.swift
//  KlyxSign/Features/Certificates
//
//  Certificate status row plus the vendored certificate manager.
//
//  Everything numeric comes from `CertificatePort`. The host type is `EngineCertificatesView`
//  because the vendored manager it embeds is already called `CertificatesView` and both
//  compile into one module.
//

import SwiftUI

struct EngineCertificatesView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var syncing = false
    @State private var showingHandoff = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            deps.screens.certificatesScreen()
                .navigationTitle("Certificates")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top) { statusBar }
        }
        .alert("Sync failed",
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
            HStack(spacing: 10) {
                Image(systemName: mirrored ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle((mirrored ? SemanticColor.positive : .warning).color)

                Text(mirrored
                     ? "Container engine has a signing certificate"
                     : "Container engine has no certificate")
                    .font(.caption.weight(.semibold))

                Spacer()

                Button(syncing ? "…" : "Sync") {
                    syncing = true
                    let ok = deps.certificates.syncToEngines()
                    syncing = false
                    if !ok { error = "The engines could not be given the current certificate." }
                }
                .buttonStyle(.bordered)
                .disabled(syncing || certificates.isEmpty)
            }

            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                let current = deps.certificates.certificates()
                    .filter { $0.expiresAt != nil }
                    .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
                if !current.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(current) { certificate in
                                CertificateExpiryPill(certificate: certificate, now: timeline.date)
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

private struct CertificateExpiryPill: View {
    let certificate: CertificateSummary
    let now: Date

    var body: some View {
        let remaining = max(0, (certificate.expiresAt ?? now).timeIntervalSince(now))
        let days = Int(remaining / 86_400)
        let hours = Int(remaining.truncatingRemainder(dividingBy: 86_400) / 3_600)
        let title = remaining > 0 ? "Expires in \(days)d \(hours)h" : "Expired"

        Text("\(certificate.nickname) · \(title)")
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((remaining > 0 ? SemanticColor.positive : .warning).color.opacity(0.12), in: Capsule())
            .foregroundStyle((remaining > 0 ? SemanticColor.positive : .warning).color)
    }
}
