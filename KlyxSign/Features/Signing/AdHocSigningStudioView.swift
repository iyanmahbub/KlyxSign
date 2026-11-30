//
//  AdHocSigningStudioView.swift
//  KlyxSign/Features/Signing
//
//  Native first-party IPA signing studio for inspecting, overriding bundle
//  identifiers/entitlements, signing, and installing packages via ports.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct AdHocSigningStudioView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @State private var currentDecision: RouteDecision?
    @State private var preflightReport: IPAPreflightReport?
    @State private var customBundleID = ""
    @State private var overrides = SigningOverrides.none
    @State private var isWorking = false
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    var body: some View {
        Form {
            Section {
                Text(deps.signing.readinessNote)
                    .font(.callout)
                    .foregroundStyle(deps.signing.isReady ? .primary : .secondary)
                deps.screens.ipaFilePicker { pickedURL in
                    Task { await loadPickedIPA(pickedURL) }
                }
            } header: {
                Text("Select Package")
            }

            if let decision = currentDecision {
                Section("Selected IPA") {
                    LabeledContent("Application", value: decision.displayName)
                    LabeledContent("Original Bundle ID", value: decision.bundleID)
                    TextField("Custom Bundle ID (optional)", text: $customBundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                if let report = preflightReport {
                    Section("Pre-Flight Audit") {
                        IPAPreflightAuditCard(
                            report: report,
                            deviceRoute: decision.mode == .springboard,
                            running: isWorking,
                            overrides: $overrides
                        ) { action in
                            overrides.enable(action)
                        }
                    }
                }

                Section("Stripping Overrides") {
                    Toggle("Strip App Extensions (.appex)", isOn: $overrides.stripAppExtensions)
                    Toggle("Strip Watch App", isOn: $overrides.stripWatchApp)
                    Toggle("Strip Unsupported App Groups", isOn: $overrides.stripAppGroups)
                }

                Section {
                    Button {
                        Task { await signAndInstall(decision: decision) }
                    } label: {
                        HStack {
                            Spacer()
                            if isWorking {
                                ProgressView().padding(.trailing, 6)
                            }
                            Text(isWorking ? "Signing Package…" : "Sign & Deliver IPA")
                                .fontWeight(.semibold)
                            Spacer()
                        }
                    }
                    .disabled(isWorking || !deps.signing.isReady)
                }
            }

            if let statusBanner {
                Section {
                    Label(statusBanner, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(SemanticColor.positive.color)
                }
            }
        }
        .navigationTitle("Signing Studio")
        .navigationBarTitleDisplayMode(.inline)
        .alert(
            "Signing Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func loadPickedIPA(_ pickedURL: URL) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let staged = try deps.containers.stageIncomingFile(from: pickedURL)
            let decision = try await deps.installRouting.evaluate(ipa: staged, requireTunnel: false)
            currentDecision = decision
            customBundleID = ""
            if let existing = decision.preflight {
                preflightReport = existing
            } else {
                preflightReport = try? await deps.ipaPreflight.audit(ipa: decision.input)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func signAndInstall(decision: RouteDecision) async {
        guard let certID = deps.signing.selectedID else {
            errorMessage = "Select an active signing certificate in Certificates first."
            return
        }
        isWorking = true
        defer { isWorking = false }
        statusBanner = nil

        let trimmedCustom = customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ArchiveSignRequest(
            input: decision.input,
            expectedBundleID: decision.bundleID,
            certificateID: certID,
            overrides: overrides,
            customBundleID: trimmedCustom.isEmpty ? nil : trimmedCustom
        )
        do {
            let artifact = try await deps.signing.sign(request)
            let message = try await deps.springBoardInstall.install(
                signedIPA: artifact,
                requireTunnel: decision.requireTunnel,
                device: deps.deviceInstall
            ) { _, _ in }
            statusBanner = message
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
