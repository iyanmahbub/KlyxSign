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
    }

    private var certificates: [CertificateSummary] { deps.certificates.certificates() }
    private var mirrored: Bool { certificates.contains(where: \.isMirroredToEngines) }

    private var statusBar: some View {
        HStack(spacing: 10) {
            Image(systemName: mirrored ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle((mirrored ? SemanticColor.positive : .warning).color)

            VStack(alignment: .leading, spacing: 1) {
                Text(mirrored
                     ? "Container engine has a signing certificate"
                     : "Container engine has no certificate")
                    .font(.caption.weight(.semibold))

                if let soonest = certificates.filter({ !$0.isExpired }).min(by: { ($0.daysLeft ?? .max) < ($1.daysLeft ?? .max) }) {
                    Text(soonest.daysLeft.map { "\(soonest.nickname) expires in \($0) day(s)" } ?? soonest.nickname)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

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
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}
