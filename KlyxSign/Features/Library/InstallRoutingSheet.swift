//
//  InstallRoutingSheet.swift
//  KlyxSign/Features/Library
//
//  Confirms SmartInstallRouter's decision and starts the job.
//
//  Dependency-free on purpose (Foundation + SwiftUI): the sheet receives plain
//  closures (`InstallActions`) from the composition layer, so it can be
//  previewed in isolation and the arch checker has nothing to catch. What the
//  two buttons DO differs by the router's decision and is not faked here:
//
//    * "Add to Containers" unpacks the IPA and registers the .app as a guest
//      that runs inside KlyxSign (no SpringBoard install, no profile expiry).
//    * "Sign & Install" signs the IPA with the selected identity and profile and asks the
//      existing installer to route it. Compatible profiles may use OTA; routes that
//      require the pairing tunnel fail clearly when the backend is unavailable.
//

import SwiftUI

/// The mode-specific work, supplied by the composition layer (KlyxRootView).
/// Closures, not protocols: the sheet is a leaf view and needs no substitution.
struct InstallActions {
    /// Unpacks the IPA and registers the guest; returns an outcome line.
    var addToContainers: (ReviewedIPA) async throws -> String
    /// Signs and installs to SpringBoard; `onProgress` reports (fraction 0...1, stage).
    var signAndInstall: (ArchiveSignRequest, _ onProgress: @escaping (Double, String) -> Void) async throws -> String
}

struct InstallRoutingSheet: View {
    let plan: RouteDecision
    let actions: InstallActions

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer
    @State private var running = false
    @State private var progress: Double?
    @State private var progressStage: String?
    @State private var outcome: String?

    @State private var installOnDevice = false
    private var deviceRoute: Bool { plan.requireTunnel || plan.mode == .springboard || installOnDevice }

    var body: some View {
        NavigationStack {
            List {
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

                Section("Delivery") {
                    if plan.mode == .container && !plan.requireTunnel {
                        Toggle("Sign and install on the Home Screen", isOn: $installOnDevice)
                            .disabled(running)
                    }
                    Text(deviceRoute ? "Sign with the selected identity, then request device installation."
                         : "Register the guest. Signing and any launch requirements are checked separately.")
                    if plan.hasExtensions {
                        Text("The routed signer cannot provision each extension yet. This IPA will not be modified.")
                    }
                }

                Section("Detected capabilities") {
                    CapabilityRow(title: "Push notifications", present: plan.hasPush)
                    CapabilityRow(title: "App extensions / widgets", present: plan.hasExtensions)
                }

                if deviceRoute && deps.deviceInstall?.isTunnelAvailable != true {
                    Section("Install route availability") {
                        Label("Pairing tunnel unavailable in this build", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(SemanticColor.warning.color)
                        Text("Over-the-air installation may still work with a compatible profile and install-method setting. Free Apple ID profiles or forced tunnel routes may fail.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let progress {
                    Section(deviceRoute ? "Signing & installing" : "Adding guest") {
                        ProgressView(value: progress) {
                            Text("\(Int(progress * 100))%")
                        }
                        if let progressStage, !progressStage.isEmpty {
                            Text(progressStage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Label(deps.signing.readinessNote,
                          systemImage: deps.signing.isReady ? "checkmark.seal" : "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(deps.signing.isReady ? SemanticColor.neutral.color : SemanticColor.warning.color)
                }

                if let outcome {
                    Section {
                        Text(outcome)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Install")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(running)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(running ? "Working…" : actionTitle) {
                        Task { await start() }
                    }
                    .disabled(running || (deviceRoute && (!deps.signing.isReady || plan.hasExtensions)))
                }
            }
        }
        .interactiveDismissDisabled(running)
    }

    private var actionTitle: String {
        deviceRoute ? "Sign & Install" : "Add to Containers"
    }

    private func start() async {
        running = true
        progress = 0
        defer {
            running = false
            progress = nil
            progressStage = nil
        }
        do {
            if !deviceRoute {
                outcome = try await actions.addToContainers(plan.input)
            } else {
                guard let id = deps.signing.selectedID else { outcome = deps.signing.readinessNote; return }
                let request = ArchiveSignRequest(input: plan.input, expectedBundleID: plan.bundleID, certificateID: id)
                outcome = try await actions.signAndInstall(request) { fraction, stage in
                    progress = fraction
                    progressStage = stage
                }
            }
        } catch {
            outcome = error.localizedDescription
        }
    }
}

struct CapabilityRow: View {
    let title: String
    let present: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: present ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(present ? Color.orange : Color.secondary)
        }
    }
}
