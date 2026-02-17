//
//  SigningIdentityPickerSection.swift
//  KlyxSign/Features/Certificates
//
//  Reusable signing identity picker displaying live OCSP Trust Status Pills
//  and Expiry Countdown Pills for each certificate via `CertificatePort`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SigningIdentityPickerSection: View {
    @EnvironmentObject private var deps: DependencyContainer
    var disabled = false
    var onSelectionChanged: (() -> Void)?

    private var identities: [CertificateSummary] {
        deps.certificates.certificates()
    }

    var body: some View {
        Section {
            if identities.isEmpty {
                Label("No signing identities imported yet. Open Certificates to add one.",
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(SemanticColor.warning.color)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { timeline in
                    ForEach(identities) { cert in
                        SigningIdentityRow(
                            certificate: cert,
                            now: timeline.date,
                            disabled: disabled
                        ) {
                            deps.certificates.selectCertificate(cert.id)
                            onSelectionChanged?()
                        }
                    }
                }
            }
        } header: {
            Text("Signing identity")
        } footer: {
            if let selected = identities.first(where: \.isSelected) {
                Text(selected.trustStatus.detailText)
            }
        }
    }
}

struct SigningIdentityRow: View {
    let certificate: CertificateSummary
    let now: Date
    var disabled = false
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: certificate.isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(certificate.isSelected ? Color.accentColor : .secondary)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(certificate.nickname)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if !certificate.teamName.isEmpty {
                            Text(certificate.teamName)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    TrustStatusPill(status: certificate.trustStatus)
                }

                HStack(spacing: 6) {
                    if let expiresAt = certificate.expiresAt {
                        ExpiryCountdownPill(expiresAt: expiresAt, now: now)
                    }
                    if !certificate.serialNumber.isEmpty {
                        Text("SN \(String(certificate.serialNumber.suffix(8)))")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if certificate.isSelected {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 26)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}
