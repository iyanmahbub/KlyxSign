//
//  IPAReviewPipelineSheet+Sections.swift
//  KlyxSign/Features/Library
//
//  Section views for the IPA review and signing pipeline.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

extension IPAReviewPipelineSheet {
    var appSummarySection: some View {
        Section {
            LabeledContent("App", value: plan.displayName)
            LabeledContent("Bundle ID", value: plan.bundleID)
            if !plan.version.isEmpty {
                LabeledContent("Version", value: plan.version)
            }
            if plan.requireTunnel {
                LabeledContent("Delivery", value: "Paired device")
            }
            LabeledContent("Detected mode") {
                Text(plan.mode.title)
                    .fontWeight(.semibold)
                    .foregroundStyle((plan.mode == .container ? SemanticColor.positive : .warning).color)
            }
        }
    }

    @ViewBuilder
    var preflightSection: some View {
        Section {
            if let report = activeReport {
                IPAPreflightAuditCard(
                    report: report,
                    deviceRoute: deviceRoute,
                    running: running || thinning,
                    signingReady: deps.signing.isReady && deps.signing.selectedID != nil,
                    overrides: $overrides,
                    onOneTapRetry: retryWithOverride
                )
            } else if loadingPreflight {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting binary, entitlements, and profile…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    var cloneSection: some View {
        Section {
            Toggle("Install as a separate clone", isOn: $cloneEnabled)
                .disabled(running || thinning)
            if cloneEnabled {
                TextField("New bundle identifier", text: $customBundleID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
                    .disabled(running || thinning)

                if !BundleIdentifierRules.isValid(customBundleID) {
                    Label("Use at least two dot-separated components with letters, numbers or hyphens.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(SemanticColor.warning.color)
                } else if !cloneBundleIDIsValid {
                    Label("The clone identifier must differ from the source app.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(SemanticColor.warning.color)
                }

                Text("The selected profile is checked against this new identifier during signing. The preflight compatibility row above describes the source app’s original ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Clone & install")
        } footer: {
            Text("A clone is a separate SpringBoard app. Push, App Groups, extensions and other entitlements still depend on what the selected profile grants.")
        }
    }

    @ViewBuilder
    var thinningSection: some View {
        if let report = activeReport, !report.architectures.isEmpty {
            Section {
                Picker("Keep architecture", selection: $selectedArchitecture) {
                    ForEach(report.architectures, id: \.self) { architecture in
                        Text(architecture).tag(architecture)
                    }
                }
                .disabled(running || thinning)

                Text(isEncrypted
                     ? "Thinning is not decryption. A FairPlay-encrypted executable remains blocked and cannot be signed through this flow."
                     : "Creates a separate IPA, retains one matching Mach-O slice, removes invalidated bundle seals and embedded profiles, then sends the copy back through IPA X-Ray. The source file is never changed.")
                    .font(.caption)
                    .foregroundStyle(isEncrypted ? SemanticColor.critical.color : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    Task { await createThinCopy() }
                } label: {
                    HStack {
                        if thinning { ProgressView().controlSize(.small) }
                        Label(thinning ? "Creating thin copy…" : "Create thin IPA copy",
                              systemImage: "scissors")
                    }
                }
                .disabled(running || thinning || isEncrypted || !report.architectures.contains(selectedArchitecture))

                if let thinningError {
                    Text(thinningError)
                        .font(.footnote)
                        .foregroundStyle(SemanticColor.critical.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                Text("Universal binary thinning")
            } footer: {
                Text("Every Mach-O file must contain the selected architecture. If any framework or extension does not, thinning stops without publishing a partial archive. The generated copy must be reviewed and signed again.")
            }
        }
    }

    var pipelineSection: some View {
        Section {
            OneViewPipelineContent()
                .padding(.vertical, 4)
        } header: {
            Text("OneView Pipeline")
        }
    }

    var deliverySection: some View {
        Section {
            if plan.mode == .container && !plan.requireTunnel {
                Toggle("Sign and install on the Home Screen", isOn: $installOnDevice)
                    .disabled(running || thinning)
            }
            Text(deviceRoute
                 ? "Sign with the selected identity, then request device installation."
                 : "Register the guest. Signing and any launch requirements are checked separately.")
            if !overrides.isEmpty && deviceRoute {
                Text("Active working-copy overrides will strip selected components without altering the imported IPA.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Delivery")
        }
    }

    var transportSection: some View {
        Section {
            Picker("Transport", selection: Binding(
                get: { deps.appDelivery.transportMode },
                set: { deps.appDelivery.transportMode = $0 }
            )) {
                ForEach(InstallTransportMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .disabled(running || thinning)
            Text(deps.appDelivery.transportMode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if deps.appDelivery.isOTAServerRunning {
                LabeledContent("OTA server") {
                    Text("Running on 127.0.0.1")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let manifest = deps.appDelivery.otaManifestURL {
                    LabeledContent("Manifest") {
                        Text(manifest.absoluteString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        } header: {
            Text("Delivery transport")
        }
    }

    var capabilitiesSection: some View {
        Section {
            CapabilityRow(title: "Push notifications", present: plan.hasPush)
            CapabilityRow(title: "App extensions / widgets", present: plan.hasExtensions)
        } header: {
            Text("Detected capabilities")
        }
    }

    @ViewBuilder
    var tunnelAvailabilitySection: some View {
        if deviceRoute && deps.deviceInstall?.isTunnelAvailable != true {
            Section {
                Label("Pairing tunnel unavailable in this build", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SemanticColor.warning.color)
                Text("Over-the-air installation may still work with a compatible profile and install-method setting. Free Apple ID profiles or forced tunnel routes may fail.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Install route availability")
            }
        }
    }

    // MARK: - Preflight fallback actions (policy lives in KlyxShared)

    var fallbackContext: RouteFallbackContext {
        RouteFallbackContext(
            tunnelAvailable: deps.deviceInstall?.isTunnelAvailable == true,
            transportMode: deps.appDelivery.transportMode,
            signingReady: deps.signing.isReady && deps.signing.selectedID != nil,
            identityCount: deps.certificates.certificates().count,
            overrides: overrides,
            prefersDeviceInstall: installOnDevice
        )
    }

    var fallbackActions: [RouteFallbackAction] {
        RouteFallbackPlanner.fallbacks(for: plan, report: activeReport, context: fallbackContext)
    }

    var fallbackSection: some View {
        RouteFallbackSection(actions: fallbackActions, running: running || thinning) { action in
            performFallback(action)
        }
    }

    var readinessSection: some View {
        Section {
            Label(deps.signing.readinessNote,
                  systemImage: deps.signing.isReady ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(deps.signing.isReady ? SemanticColor.neutral.color : SemanticColor.warning.color)
        }
    }

    @ViewBuilder
    var recoveryAndOutcomeSection: some View {
        if let failureDiagnostic {
            Section {
                SigningDiagnosticCoach(
                    diagnostic: failureDiagnostic,
                    technicalDetails: failureDetails,
                    transcript: deps.pipeline.logTranscript(),
                    onAction: performDiagnosticAction
                )
                .padding(.vertical, 4)
            } header: {
                Text("Diagnostic Error Coach")
            }
        } else if let outcome {
            Section {
                Text(outcome)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var isPrimaryDisabled: Bool {
        if running || thinning || isEncrypted { return true }
        if cloneEnabled && !cloneBundleIDIsValid { return true }
        if deviceRoute && !deps.signing.isReady { return true }
        return false
    }

    var actionTitle: String {
        if !deviceRoute { return "Add to Containers" }
        return cloneEnabled ? "Clone & Install" : "Sign & Install"
    }
}
