import Foundation
import SwiftUI

struct OnDeviceSetupView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var snapshot = DevicePairingSnapshot()
    @State private var isProbing = false
    @State private var isPairing = false
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section("LocalDevVPN tunnel") {
                LabeledContent("Endpoint", value: snapshot.tunnelEndpoint ?? "10.7.0.1:49152")
                statusLine(
                    title: tunnelTitle,
                    symbol: tunnelSymbol,
                    color: tunnelColor
                )
                if let detail = snapshot.detail, snapshot.tunnelStatus != .checking {
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    Task { await checkTunnel() }
                } label: {
                    Label(isProbing ? "Checking tunnel…" : "Check tunnel readiness",
                          systemImage: "arrow.clockwise")
                }
                .disabled(isProbing)
                if snapshot.tunnelStatus == .unavailable {
                    Button {
                        deps.devicePairing.openKlyxSignSettings()
                    } label: {
                        Label("Review Local Network permission", systemImage: "gear")
                    }
                }
                if let localDevVPN = URL(string: "https://apps.apple.com/app/id6755608044") {
                    Link(destination: localDevVPN) {
                        Label("Get LocalDevVPN", systemImage: "arrow.down.app")
                    }
                }
            }

            Section("On-device pairing") {
                statusLine(title: pairingTitle,
                           symbol: snapshot.pairingStatus == .paired ? "checkmark.seal.fill" : "iphone.and.arrow.forward",
                           color: snapshot.pairingStatus == .paired ? .green : .secondary)

                if let code = snapshot.pairingCode {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Pairing code").font(.caption).foregroundStyle(.secondary)
                        Text(code)
                            .font(.system(size: 34, weight: .bold, design: .rounded).monospacedDigit())
                            .tracking(7)
                            .accessibilityLabel("Pairing code \(code.enumerated().map { "\($0.element)" }.joined(separator: " "))")
                        Text("Also visible on your Lock Screen and in Dynamic Island while pairing.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                if let error = pairingError {
                    Text(error).font(.footnote).foregroundStyle(.red)
                } else if snapshot.pairingStatus != .paired {
                    Text("Start pairing, then approve KlyxSign in the iOS system pairing sheet. Keep LocalDevVPN connected.")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Button {
                    Task { await startPairing() }
                } label: {
                    Label(isPairing ? "Waiting for system pairing…" : "Pair this iPhone",
                          systemImage: "link.badge.plus")
                }
                .disabled(isPairing || snapshot.pairingStatus == .paired || snapshot.tunnelStatus == .checking)

                if isPairing {
                    Button(role: .destructive) {
                        deps.devicePairing.cancelPairing()
                        isPairing = false
                    } label: {
                        Label("Cancel pairing", systemImage: "xmark.circle")
                    }
                }
            }

            Section("Developer Mode") {
                statusLine(title: developerModeTitle,
                           symbol: snapshot.developerMode == .confirmedByPairing ? "checkmark.shield.fill" : "gearshape.2",
                           color: snapshot.developerMode == .confirmedByPairing ? .green : .orange)
                Text("Apple requires Developer Mode for developer-signed pairing. iOS does not expose a public API to toggle it; enable it in Settings, restart when prompted, then return here.")
                    .font(.footnote).foregroundStyle(.secondary)
                Button {
                    deps.devicePairing.openDeveloperModeSettings()
                } label: {
                    Label("Open Developer Mode Settings", systemImage: "hammer")
                }
            }
        }
        .navigationTitle("Device Setup")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            deps.devicePairing.onSnapshotChange = { newValue in
                snapshot = newValue
                isPairing = newValue.pairingStatus == .starting ||
                    newValue.pairingStatus == .waitingForConfirmation ||
                    newValue.pairingStatus == .codeAvailable
            }
            await deps.devicePairing.refresh()
            snapshot = deps.devicePairing.snapshot
        }
        .onDisappear {
            deps.devicePairing.onSnapshotChange = nil
        }
        .alert("Device setup", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK", role: .cancel) { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var tunnelTitle: String {
        switch snapshot.tunnelStatus {
        case .unchecked: return "Not checked"
        case .checking: return "Checking…"
        case .connected: return "LocalDevVPN reachable"
        case .unavailable: return "Tunnel unavailable"
        }
    }

    private var tunnelSymbol: String {
        snapshot.tunnelStatus == .connected ? "checkmark.circle.fill" : "network"
    }

    private var tunnelColor: Color {
        switch snapshot.tunnelStatus {
        case .connected: return .green
        case .unavailable: return .red
        case .unchecked, .checking: return .secondary
        }
    }

    private var pairingTitle: String {
        switch snapshot.pairingStatus {
        case .notPaired: return "Not paired"
        case .starting: return "Starting pairing…"
        case .waitingForConfirmation: return "Waiting for approval"
        case .codeAvailable: return "Code ready — approve on device"
        case .paired: return "Pairing record secured"
        case .unsupported: return "Requires iOS 27 or later"
        case .failed(_): return "Pairing failed"
        }
    }

    private var pairingError: String? {
        if case .failed(let message) = snapshot.pairingStatus { return message }
        return nil
    }

    private var developerModeTitle: String {
        switch snapshot.developerMode {
        case .unverified: return "Not verified"
        case .manualActionRequired: return "Enable in Settings to pair"
        case .confirmedByPairing: return "Confirmed by successful pairing"
        }
    }

    private func statusLine(title: String, symbol: String, color: Color) -> some View {
        Label(title, systemImage: symbol)
            .foregroundStyle(color)
    }

    @MainActor
    private func checkTunnel() async {
        isProbing = true
        defer { isProbing = false }
        let result = await deps.devicePairing.probeTunnel()
        snapshot = deps.devicePairing.snapshot
        if !result.isReachable {
            alertMessage = "LocalDevVPN was not reachable at \(result.endpoint). Connect LocalDevVPN, allow Local Network access, then retry.\n\n\(result.detail)"
        }
    }

    @MainActor
    private func startPairing() async {
        do {
            try await deps.devicePairing.beginPairing()
            snapshot = deps.devicePairing.snapshot
        } catch {
            snapshot = deps.devicePairing.snapshot
            alertMessage = error.localizedDescription
        }
    }
}
