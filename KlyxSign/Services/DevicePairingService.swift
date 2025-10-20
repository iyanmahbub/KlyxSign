import Combine
import Foundation
import KlyxShared
import UIKit

/// Host adapter for Apple's iOS 27 device-initiated pairing flow. The first-party
/// pairing host owns the RemotePairing protocol implementation; this service
/// exposes only KlyxSign DTOs, probes LocalDevVPN, protects the resulting record,
/// and coordinates the pairing Live Activity.
@MainActor
final class DevicePairingService: DevicePairingPort {
    private let host: RemotePairingHostService
    private let address: () -> String
    private let recordStore: PairingRecordStore
    private let tunnelProbe: @MainActor (String, UInt16) async -> DeviceTunnelProbeResult
    private var cancellables: Set<AnyCancellable> = []

    private(set) var snapshot: DevicePairingSnapshot
    var onSnapshotChange: (@MainActor (DevicePairingSnapshot) -> Void)?

    init(host: RemotePairingHostService? = nil,
         recordStore: PairingRecordStore? = nil,
         address: @escaping () -> String = { Klyx.pairingTunnelAddress },
         tunnelProbe: @escaping @MainActor (String, UInt16) async -> DeviceTunnelProbeResult = { address, port in
             await LocalDevVPNTunnelProbe.probe(address: address, port: port)
         }) {
        let resolvedRecordStore = recordStore ?? PairingRecordStore(url: LockdownPairingRecord.defaultPairingFileURL)
        self.host = host ?? RemotePairingHostService(outputURL: resolvedRecordStore.url)
        self.recordStore = resolvedRecordStore
        self.address = address
        self.tunnelProbe = tunnelProbe

        var initial = DevicePairingSnapshot()
        if resolvedRecordStore.containsRecord {
            do {
                try resolvedRecordStore.protectExistingRecord()
                initial.apply(.pairingCompleted)
            } catch {
                initial.apply(.pairingFailed(error.localizedDescription))
            }
        }
        snapshot = initial
        observePairingHost()
    }

    func refresh() async {
        _ = await probeTunnel()
        if recordStore.containsRecord, snapshot.pairingStatus != .paired {
            do {
                try recordStore.protectExistingRecord()
                apply(.pairingCompleted)
            } catch {
                apply(.pairingFailed(error.localizedDescription))
            }
        }
    }

    func probeTunnel() async -> DeviceTunnelProbeResult {
        await probeTunnel(address: address())
    }

    func probeTunnel(address target: String) async -> DeviceTunnelProbeResult {
        apply(.tunnelCheckStarted)
        let result = await tunnelProbe(target, Klyx.pairingTunnelPort)
        apply(.tunnelCheckCompleted(result))
        return result
    }

    func beginPairing() async throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= 27 else {
            apply(.pairingUnsupported)
            throw DevicePairingError.unsupportedOS
        }
        guard !host.running else { throw DevicePairingError.pairingAlreadyRunning }
        if recordStore.containsRecord {
            do {
                try recordStore.protectExistingRecord()
            } catch {
                throw DevicePairingError.secureStorageFailed(error.localizedDescription)
            }
            apply(.pairingCompleted)
            throw DevicePairingError.alreadyPaired
        }

        let probe = await probeTunnel()
        guard probe.isReachable else {
            throw DevicePairingError.tunnelUnavailable(endpoint: probe.endpoint, reason: probe.detail)
        }

        apply(.pairingStarted)
        if #available(iOS 16.2, *) {
            LiveActivityCoordinator.shared.beginPairing()
        }
        host.start()
    }

    func cancelPairing() {
        host.stop()
        apply(.pairingCancelled)
        if #available(iOS 16.2, *) {
            LiveActivityCoordinator.shared.endPairing(status: "Pairing cancelled")
        }
    }

    func openKlyxSignSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }

    func openDeveloperModeSettings() {
        // iOS has no public API for toggling or querying Developer Mode. This Settings
        // URL is a best-effort deep link; the app never changes the system setting.
        guard let url = URL(string: "App-prefs:root=Privacy&path=DEVELOPER_MODE") else {
            openKlyxSignSettings()
            return
        }
        UIApplication.shared.open(url) { [weak self] opened in
            guard !opened else { return }
            Task { @MainActor [weak self] in self?.openKlyxSignSettings() }
        }
    }

    static func isSixDigitPairingCode(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 6 && bytes.allSatisfy { (48...57).contains($0) }
    }

    private func observePairingHost() {
        host.$pin.sink { [weak self] code in
            guard let code else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard Self.isSixDigitPairingCode(code) else {
                    self.host.stop()
                    self.failPairing(DevicePairingError.invalidPairingCode.localizedDescription)
                    return
                }
                self.apply(.pairingCodeReceived(code))
                if #available(iOS 16.2, *) {
                    LiveActivityCoordinator.shared.updatePairingCode(code)
                }
            }
        }
        .store(in: &cancellables)

        host.$done.sink { [weak self] completed in
            guard completed else { return }
            Task { @MainActor [weak self] in self?.completePairing() }
        }
        .store(in: &cancellables)

        host.$error.sink { [weak self] message in
            guard let message, !message.isEmpty else { return }
            Task { @MainActor [weak self] in self?.failPairing(message) }
        }
        .store(in: &cancellables)
    }

    private func completePairing() {
        guard recordStore.containsRecord else {
            failPairing("The system pairing flow ended without creating a pairing record.")
            return
        }

        do {
            try recordStore.protectExistingRecord()
        } catch {
            failPairing(DevicePairingError.secureStorageFailed(error.localizedDescription).localizedDescription)
            return
        }

        apply(.pairingCompleted)
        if #available(iOS 16.2, *) {
            LiveActivityCoordinator.shared.endPairing(status: "Paired", succeeded: true)
        }
    }

    private func failPairing(_ message: String) {
        apply(.pairingFailed(message))
        if #available(iOS 16.2, *) {
            LiveActivityCoordinator.shared.endPairing(status: "Pairing failed")
        }
    }

    private func apply(_ event: DevicePairingEvent) {
        snapshot.apply(event)
        onSnapshotChange?(snapshot)
    }
}
