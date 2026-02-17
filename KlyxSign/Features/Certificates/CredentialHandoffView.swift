//
//  CredentialHandoffView.swift
//  KlyxSign/Features/Certificates
//
//  KlyxSign-first, user-mediated import for signing credentials and an optional pairing record.
//  All file access and credential storage stays behind the handoff and screen ports.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct CredentialHandoffView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @Environment(\.dismiss) private var dismiss

    @State private var selectedFiles: [URL] = []
    @State private var password = ""
    @State private var nickname = ""
    @State private var importing = false
    @State private var error: String?
    @State private var report: CredentialHandoffReport?

    private var p12URL: URL? {
        selectedFiles.first { ["p12", "pfx"].contains($0.pathExtension.lowercased()) }
    }

    private var profileURL: URL? {
        selectedFiles.first { $0.pathExtension.lowercased() == "mobileprovision" }
    }

    private var pairingRecordURL: URL? {
        selectedFiles.first {
            ["plist", "pairing", "mobiledevicepairing"].contains($0.pathExtension.lowercased())
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    KlyxSourceIdentityCard()

                    VStack(alignment: .leading, spacing: 8) {
                        Label("Import Existing Signing Credentials", systemImage: "signature")
                            .font(.headline)
                        Text("Select a matching .p12 and .mobileprovision from Files. KlyxSign reads only the files you choose and stores the identity locally.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16))

                    VStack(alignment: .leading, spacing: 12) {
                        Text("Files to import")
                            .font(.subheadline.weight(.semibold))
                        deps.screens.credentialFilePicker { urls in
                            guard !urls.isEmpty else { return }
                            var newlyStaged: [URL] = []
                            do {
                                for url in urls {
                                    newlyStaged.append(try deps.containers.stageUniqueIncomingFile(from: url))
                                }
                                selectedFiles.forEach { deps.containers.discardStagedFile($0) }
                                selectedFiles = newlyStaged
                                error = nil
                                report = nil
                            } catch {
                                newlyStaged.forEach { deps.containers.discardStagedFile($0) }
                                self.error = error.localizedDescription
                            }
                        }

                        CredentialHandoffFileRow(title: "Private key", filename: p12URL?.lastPathComponent, required: true)
                        CredentialHandoffFileRow(title: "Provisioning profile", filename: profileURL?.lastPathComponent, required: true)
                        CredentialHandoffFileRow(title: "Pairing record", filename: pairingRecordURL?.lastPathComponent, required: false)

                        Text("The .p12 and .mobileprovision must belong together. Pairing records are optional and checked for a supported format before import.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1))

                    VStack(alignment: .leading, spacing: 12) {
                        SecureField(".p12 password", text: $password)
                            .textContentType(.password)
                        TextField("Certificate nickname (optional)", text: $nickname)
                            .textInputAutocapitalization(.words)
                    }
                    .padding(16)
                    .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary, lineWidth: 1))

                    if let error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if let report {
                        handoffResult(report)
                    }

                    Button(importing ? "Importing…" : "Import credentials") {
                        Task { await importCredentials() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(importing || p12URL == nil || profileURL == nil)
                    .frame(maxWidth: .infinity)
                }
                .padding(20)
            }
            .navigationTitle("KlyxSign Credentials")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                        .disabled(importing)
                }
            }
        }
        .interactiveDismissDisabled(importing)
        .onDisappear {
            if !importing { cleanupStagedFiles() }
        }
    }

    private func cleanupStagedFiles() {
        selectedFiles.forEach { deps.containers.discardStagedFile($0) }
    }

    private func handoffResult(_ result: CredentialHandoffReport) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(result.wasDuplicate ? "Already added \(result.certificateNickname)" : "Imported \(result.certificateNickname)",
                  systemImage: result.wasDuplicate ? "checkmark.seal" : "checkmark.seal.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
            TimelineView(.periodic(from: .now, by: 60)) { timeline in
                Text(expiryText(result.certificateExpiresAt, now: timeline.date))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.green.opacity(0.12), in: Capsule())
            }
            if result.pairingImported {
                Label("Pairing record imported", systemImage: "iphone.and.arrow.forward")
                    .font(.caption)
            } else if pairingRecordURL == nil {
                Text("No pairing record was selected. You can add one later in Settings → Installing.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let pairingWarning = result.pairingWarning {
                Text(pairingWarning)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.green.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
    }

    private func expiryText(_ date: Date, now: Date) -> String {
        let seconds = max(0, date.timeIntervalSince(now))
        guard seconds > 0 else { return "Certificate expired" }
        let days = Int(seconds / 86_400)
        let hours = Int(seconds.truncatingRemainder(dividingBy: 86_400) / 3_600)
        return "Expires in \(days)d \(hours)h"
    }

    @MainActor
    private func importCredentials() async {
        guard let p12URL, let profileURL else { return }
        importing = true
        error = nil
        report = nil
        defer { importing = false }

        do {
            report = try await deps.credentialHandoff.importCredentials(
                CredentialHandoffRequest(pkcs12URL: p12URL,
                                         provisioningProfileURL: profileURL,
                                         pairingRecordURL: pairingRecordURL,
                                         password: password,
                                         nickname: nickname)
            )
            password = ""
            deps.feedback.impact()
            cleanupStagedFiles()
        } catch {
            self.error = error.localizedDescription
        }
    }
}

private struct CredentialHandoffFileRow: View {
    let title: String
    let filename: String?
    let required: Bool

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: filename == nil ? "circle.dashed" : "checkmark.circle.fill")
                .foregroundStyle(filename == nil ? Color.secondary : Color.green)
            VStack(alignment: .leading, spacing: 2) {
                Text(title + (required ? " · required" : " · optional"))
                    .font(.caption.weight(.medium))
                Text(filename ?? "Not selected")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
    }
}
