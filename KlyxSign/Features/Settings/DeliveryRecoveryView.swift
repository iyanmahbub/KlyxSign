import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct DeliveryRecoveryView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var attempts: [DeliveryAttemptSummary] = []
    @State private var selectedAttempt: DeliveryAttemptSummary?
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Text("KlyxSign cannot query the iPhone's installed-app inventory. Check the Home Screen on the intended device before recording a result. A transport or iOS prompt is not proof that installation finished.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if attempts.isEmpty {
                Section {
                    if #available(iOS 17.0, *) {
                        ContentUnavailableView("No unresolved deliveries", systemImage: "checkmark.circle",
                                               description: Text("New install attempts will appear here if their result needs checking."))
                    } else {
                        Label("No unresolved deliveries", systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section("Check these attempts") {
                    ForEach(attempts) { attempt in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(attempt.bundleID)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 8)
                                Text(attempt.status.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(SemanticColor.warning.color)
                                    .multilineTextAlignment(.trailing)
                            }

                            HStack(spacing: 6) {
                                if !attempt.version.isEmpty { Text("Version \(attempt.version)") }
                                Text("·")
                                Text(attempt.channel == .pairedDevice ? "Paired device" : "iOS install prompt")
                                Text("·")
                                Text(attempt.createdAt.formatted(date: .abbreviated, time: .shortened))
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)

                            Text("IPA SHA-256: \(attempt.ipaSHA256)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.tertiary)
                                .textSelection(.enabled)

                            Button("Check device result…") {
                                selectedAttempt = attempt
                            }
                            .font(.subheadline.weight(.medium))
                            .buttonStyle(.borderless)
                        }
                        .padding(.vertical, 5)
                    }
                }
            }
        }
        .navigationTitle("Delivery recovery")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    reload()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .accessibilityHint("Reload saved delivery attempts")
            }
        }
        .refreshable { reload() }
        .task { reload() }
        .confirmationDialog("Check the iPhone before choosing", isPresented: isConfirming, titleVisibility: .visible) {
            Button("I checked; the app is installed") { record(installed: true) }
            Button("I checked; the app is not installed", role: .destructive) { record(installed: false) }
            Button("Cancel", role: .cancel) { selectedAttempt = nil }
        } message: {
            if let selectedAttempt {
                Text("Check \(selectedAttempt.bundleID) version \(selectedAttempt.version) on the intended iPhone. KlyxSign cannot verify this automatically. Recording a result only closes this warning; it does not retry or change the installation.")
            }
        }
        .alert("Could not update delivery history",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { selectedAttempt != nil }, set: { if !$0 { selectedAttempt = nil } })
    }

    private func reload() {
        do {
            attempts = try deps.deliveryRecovery.unresolvedAttempts()
                .sorted { $0.createdAt > $1.createdAt }
            error = nil
        } catch {
            attempts = []
            self.error = error.localizedDescription
        }
    }

    private func record(installed: Bool) {
        guard let attempt = selectedAttempt else { return }
        do {
            try deps.deliveryRecovery.recordDeviceCheck(installed: installed, attemptID: attempt.id)
            selectedAttempt = nil
            reload()
        } catch {
            selectedAttempt = nil
            self.error = error.localizedDescription
        }
    }
}
