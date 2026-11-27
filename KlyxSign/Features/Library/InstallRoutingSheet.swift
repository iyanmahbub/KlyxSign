//
//  InstallRoutingSheet.swift
//  KlyxSign/Features/Library
//
//  Confirms SmartInstallRouter's decision and starts the job.
//
//  First attempt at this file kept the vendored HTTP server and HTTPS listener in its
//  imports. It is now dependency-free on purpose (Foundation + SwiftUI), which is
//  also what lets the sheet be previewed in isolation.
//
//  The two buttons reflect what the engine can actually do today (see README, "Known
//  gaps"): installing goes through `SigningEngineService`, which reports
//  `isReady == false` and says why. Nothing here pretends otherwise.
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

struct InstallRoutingSheet: View {
    let plan: RouteDecision
    let ipa: URL?
    /// Passed in, not read from a singleton: the sheet is also used from previews.
    let onSign: (URL) async throws -> URL

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer
    @State private var running = false
    @State private var progress: Double?
    @State private var outcome: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    LabeledContent("App", value: plan.displayName)
                    LabeledContent("Bundle ID", value: plan.bundleID)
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

                if let progress {
                    Section("Signing") {
                        ProgressView(value: progress) {
                            Text("\(Int(progress * 100))%")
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
        defer { running = false }
        do {
            let output = try await onSign(ipa)
            outcome = "Signed \(output.lastPathComponent)."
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
