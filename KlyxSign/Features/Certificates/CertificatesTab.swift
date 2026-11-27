//
//  CertificatesTab.swift
//  KlyxSign
//
//  Embeds KlyxSignerUI's certificate manager and shows whether the KlyxSandbox
//  engines actually have a usable certificate (CertificateSyncService).
//
//  CertificatesView's environment requirements (Engines/KlyxSignerUI/Sources/CertificatesView.swift):
//    @EnvironmentObject var state: AppState
//    @EnvironmentObject var certImport: CertificateImportCoordinator
//  Both are injected at the root.
//

import SwiftUI

struct CertificatesTab: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var certImport: CertificateImportCoordinator
    @StateObject private var sync = CertificateSyncService.shared
    @State private var syncing = false

    var body: some View {
        NavigationStack {
            CertificatesView()
                .navigationTitle("Certificates")
                .navigationBarTitleDisplayMode(.inline)
                .safeAreaInset(edge: .top) { engineStatusBar }
        }
        // Keep the engine mirror fresh whenever a certificate is created or imported.
        .onChange(of: state.certificates) { _, _ in
            syncing = true
            _ = sync.syncCurrentCertificate(from: state)
            syncing = false
        }
    }

    private var engineStatusBar: some View {
        HStack(spacing: 10) {
            Image(systemName: sync.enginesHaveCertificate ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(sync.enginesHaveCertificate ? Color.green : Color.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(sync.enginesHaveCertificate
                     ? "Container engine has a signing certificate"
                     : "Container engine has no certificate")
                    .font(.caption.weight(.semibold))
                if let error = sync.lastError {
                    Text(error).font(.caption2).foregroundStyle(.secondary)
                } else if let date = sync.lastSyncDate {
                    Text("Mirrored \(date.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(syncing ? "…" : "Sync") {
                syncing = true
                _ = sync.syncCurrentCertificate(from: state)
                syncing = false
            }
            .buttonStyle(.bordered)
            .disabled(syncing || state.certificates.isEmpty)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }
}
