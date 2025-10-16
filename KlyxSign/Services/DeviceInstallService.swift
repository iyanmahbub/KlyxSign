import Foundation
import KlyxShared

/// One paired device over the first-party Lockdown/AFC/InstallationProxy transport.
/// A pairing file is a prerequisite, not a successful handshake or an installation receipt.
@MainActor
protocol PairingBackend {
    var isLinked: Bool { get }
    var hasPairingRecord: Bool { get }
    func check(address: String) async throws -> String
    func install(_ ipa: URL, address: String, progress: @escaping (Int, String) -> Void) async throws
}

@MainActor
private struct NativePairingBackend: PairingBackend {
    var isLinked: Bool {
        LockdownPairingRecord.isTunnelSupportedInBuild
    }
    var hasPairingRecord: Bool {
        let store = PairingRecordStore(url: LockdownPairingRecord.defaultPairingFileURL)
        guard store.containsRecord else { return false }
        if store.isProtected { return true }
        do {
            try store.protectExistingRecord()
            return store.isProtected
        } catch {
            return false
        }
    }

    func check(address: String) async throws -> String {
        let record = try LockdownPairingRecord.load()
        return try await LockdownMuxClient.checkReachability(
            pairing: record,
            address: address,
            port: Klyx.pairingTunnelPort
        )
    }

    func install(_ ipa: URL, address: String, progress: @escaping (Int, String) -> Void) async throws {
        let record = try LockdownPairingRecord.load()
        try await LockdownMuxClient.installIPA(
            at: ipa,
            pairing: record,
            address: address,
            port: Klyx.pairingTunnelPort
        ) { percent, stage in
            Task { @MainActor in
                progress(percent, stage)
            }
        }
    }
}

@MainActor
final class DeviceInstallService: DeviceInstallPort {
    private let backend: PairingBackend
    private let address: () -> String
    private let tunnelProbe: @MainActor (String) async -> DeviceTunnelProbeResult
    private var installing = false

    init(backend: PairingBackend? = nil,
         address: @escaping () -> String,
         tunnelProbe: @escaping @MainActor (String) async -> DeviceTunnelProbeResult = { address in
             await LocalDevVPNTunnelProbe.probe(address: address, port: Klyx.pairingTunnelPort)
         }) {
        self.backend = backend ?? NativePairingBackend()
        self.address = address
        self.tunnelProbe = tunnelProbe
    }

    var isTunnelAvailable: Bool { backend.isLinked }
    var isPaired: Bool { backend.hasPairingRecord }

    static func activityStage(_ rawStage: String) -> String {
        switch rawStage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "tunnel": return "Checking LocalDevVPN"
        case "upload", "transfer", "transferring": return "Transferring"
        case "install", "installing": return "Installing"
        case "done", "installed": return "Installed (transport-reported)"
        case "": return "Installing"
        default: return rawStage
        }
    }

    func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws {
        guard isTunnelAvailable else { throw DeviceInstallError.unavailable }
        guard isPaired else { throw DeviceInstallError.notPaired }
        guard !installing else { throw DeviceInstallError.busy }
        installing = true
        defer { installing = false }

        let target = address() // Don't probe one address and install on another.
        progress(0, "Checking LocalDevVPN")
        let tunnel = await tunnelProbe(target)
        guard tunnel.isReachable else {
            throw DeviceInstallError.preflightFailure(
                "LocalDevVPN tunnel \(tunnel.endpoint) is not reachable: \(tunnel.detail)"
            )
        }
        progress(0, "Checking pairing")
        do {
            try Task.checkCancellation()
            _ = try await backend.check(address: target)
            try Task.checkCancellation()
        } catch {
            throw DeviceInstallError.preflightFailure(error.localizedDescription)
        }
        do {
            try await backend.install(signedIPA, address: target) { percent, stage in
                progress(percent, Self.activityStage(stage))
            }
        } catch {
            // Once the install operation is dispatched, a lost response cannot
            // prove whether the device accepted the package. Preserve that ambiguity.
            throw DeviceInstallError.outcomeUnknown(error.localizedDescription)
        }
    }
}

enum DeviceInstallError: LocalizedError, Equatable {
    case unavailable, notPaired, busy
    case preflightFailure(String)
    case outcomeUnknown(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: return "The pairing transport is unavailable in this build. Use a device build on a compatible iPhone."
        case .notPaired: return "No protected pairing record. Pair this iPhone in Settings → Device Setup first."
        case .busy: return "A device installation is already running."
        case let .preflightFailure(reason): return "The device check failed before upload: \(reason)"
        case let .outcomeUnknown(reason): return "The install response was interrupted. Check the device before retrying: \(reason)"
        }
    }
}
