//
//  SigningIdentitiesListView.swift
//  KlyxSign/Features/Certificates
//
//  Native first-party signing identities list rendered inside `EngineCertificatesView`.
//  Uses `CertificatePort`, `CertificateTrustPort`, and `AppleIDAuthView`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SigningIdentitiesListView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @State private var certificates: [CertificateSummary] = []
    @State private var showingAppleIDSheet = false

    var body: some View {
        List {
            Section {
                Button {
                    showingAppleIDSheet = true
                } label: {
                    Label("Sign In with Apple Developer ID", systemImage: "person.badge.key.fill")
                }
            } footer: {
                Text("Provision a 7-day free or 365-day paid Apple Development certificate directly on device.")
            }

            Section("Installed Identities (\(certificates.count))") {
                if certificates.isEmpty {
                    Text("No signing identities imported yet. Import a .p12 + .mobileprovision above or sign in with an Apple ID.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(certificates) { cert in
                        identityRow(cert)
                            .swipeActions {
                                Button(role: .destructive) {
                                    deps.certificates.deleteCertificate(cert.id)
                                    reload()
                                } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                }
            }
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $showingAppleIDSheet) {
            NavigationStack {
                AppleIDAuthView { _ in
                    reload()
                }
                .environmentObject(deps)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Close") { showingAppleIDSheet = false }
                    }
                }
            }
        }
    }

    private func identityRow(_ cert: CertificateSummary) -> some View {
        Button {
            deps.certificates.selectCertificate(cert.id)
            reload()
        } label: {
            HStack(alignment: .top, spacing: KlyxTokens.Spacing.small) {
                Image(systemName: cert.isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(cert.isSelected ? Color.accentColor : .secondary)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text(cert.nickname)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    if !cert.teamName.isEmpty {
                        Text(cert.teamName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if !cert.serialNumber.isEmpty {
                        Text("Serial \(cert.serialNumber)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                    }
                    HStack(spacing: 6) {
                        TrustStatusPill(status: cert.trustStatus)
                        if let expiresAt = cert.expiresAt {
                            ExpiryCountdownPill(expiresAt: expiresAt, now: Date())
                        }
                    }
                }
                Spacer()
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }

    private func reload() {
        certificates = deps.certificates.certificates()
    }
}
