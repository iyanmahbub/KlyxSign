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
//    * "Sign & Install" signs the IPA with the mirrored certificate and asks the
//      existing installer to route it. Compatible profiles may use OTA; routes that
//      require the pairing tunnel fail clearly in the default build (see the warning).
//

import SwiftUI

/// Value type the sheet renders. Mirrors the routing decision without carrying the
/// engine's `InstallPlan` (which is declared in Services/ and therefore out of bounds
/// for Features/).
struct RouteDecision: Identifiable, Hashable {
    enum Mode: String, Hashable {
        case container
        case springboard

        var title: String { self == .container ? "Container" : "SpringBoard" }
    }

    var id = UUID()
    var mode: Mode
    var displayName: String
    var bundleID: String
    var version: String
    var hasPush: Bool
    var hasExtensions: Bool
    var reasons: [String]

    var summary: String {
        switch mode {
        case .container: return "Runs inside KlyxSign. No install, no profile expiry."
        case .springboard: return "Installs to the home screen: " + reasons.joined(separator: ", ")
        }
    }
}

/// The mode-specific work, supplied by the composition layer (KlyxRootView).
/// Closures, not protocols: the sheet is a leaf view and needs no substitution.
struct InstallActions {
    /// Unpacks the IPA and registers the guest; returns an outcome line.
    var addToContainers: (URL) async throws -> String
    /// Signs and installs to SpringBoard; `onProgress` reports (fraction 0...1, stage).
    var signAndInstall: (URL, _ onProgress: @escaping (Double, String) -> Void) async throws -> String
}

struct InstallRoutingSheet: View {
    let plan: RouteDecision
    let ipa: URL?
    /// Live tunnel progress from the workspace (set while a `klyxsign://install`
    /// job runs elsewhere); the sheet's own runs report through `onProgress`.
    let installProgress: (percent: Int, stage: String)?
    let actions: InstallActions

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer
    @State private var running = false
    @State private var progress: Double?
    @State private var progressStage: String?
    @State private var outcome: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("App", value: plan.displayName)
                    LabeledContent("Bundle ID", value: plan.bundleID)
                    if !plan.version.isEmpty {
                        LabeledContent("Version", value: plan.version)
                    }
                    LabeledContent("Detected mode") {
                        Text(plan.mode.title)
                            .fontWeight(.semibold)
                            .foregroundStyle((plan.mode == .container ? SemanticColor.positive : .warning).color)
                    }
                }

                Section {
                    Label(plan.summary, systemImage: plan.mode == .container ? "shippingbox" : "square.and.arrow.down")
                } footer: {
                    if plan.mode == .springboard {
                        Text("Rebuilding this app to install would strip its extensions and push support, so Container mode is not offered.")
                    } else {
                        Text("No push notifications or app extensions were found, so it runs inside KlyxSign.")
                    }
                }

                Section("Detected capabilities") {
                    CapabilityRow(title: "Push notifications", present: plan.hasPush)
                    CapabilityRow(title: "App extensions / widgets", present: plan.hasExtensions)
                }

                if plan.mode == .springboard && deps.deviceInstall?.isTunnelAvailable != true {
                    Section("Install route availability") {
                        Label("Pairing tunnel unavailable in this build", systemImage: "exclamationmark.triangle")
                            .foregroundStyle(SemanticColor.warning.color)
                        Text("Over-the-air installation may still work with a compatible profile and install-method setting. Free Apple ID profiles or forced tunnel routes may fail.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if let progress {
                    Section(plan.mode == .container ? "Installing" : "Signing & installing") {
                        ProgressView(value: progress) {
                            Text("\(Int(progress * 100))%")
                        }
                        if let progressStage, !progressStage.isEmpty {
                            Text(progressStage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let installProgress {
                    Section("Installing") {
                        ProgressView(value: Double(installProgress.percent) / 100) {
                            Text("\(installProgress.percent)%")
                        }
                        if !installProgress.stage.isEmpty {
                            Text(installProgress.stage)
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
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(running ? "Working…" : actionTitle) {
                        Task { await start() }
                    }
                    .disabled(running || ipa == nil || !deps.signing.isReady)
                }
            }
        }
    }

    private var actionTitle: String {
        plan.mode == .container ? "Add to Containers" : "Sign & Install"
    }

    private func start() async {
        guard let ipa else { return }
        guard deps.signing.isReady else {
            outcome = deps.signing.readinessNote
            return
        }
        running = true
        progress = 0
        defer {
            running = false
            progress = nil
            progressStage = nil
        }
        do {
            switch plan.mode {
            case .container:
                outcome = try await actions.addToContainers(ipa)
            case .springboard:
                outcome = try await actions.signAndInstall(ipa) { fraction, stage in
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
