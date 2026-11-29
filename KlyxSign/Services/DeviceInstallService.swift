import Foundation

/// One paired device, using the ABI declared in sayoidev.h. A pairing file is
/// a prerequisite, not a successful handshake or an installation receipt.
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
        #if targetEnvironment(simulator)
        return false
        #else
        // The iphoneos target cannot link without the Rust implementation.
        return true
        #endif
    }
    var hasPairingRecord: Bool { DeviceLink.isPaired }

    func check(address: String) async throws -> String {
        try await DeviceLink.check(address: address, port: 49152)
    }

    func install(_ ipa: URL, address: String, progress: @escaping (Int, String) -> Void) async throws {
        try await DeviceLink.install(ipa: ipa, address: address, port: 49152, progress: progress)
    }
}

@MainActor
final class DeviceInstallService: DeviceInstallPort {
    private let backend: PairingBackend
    private let address: () -> String
    private var installing = false

    init(backend: PairingBackend? = nil, address: @escaping () -> String) {
        self.backend = backend ?? NativePairingBackend()
        self.address = address
    }

    var isTunnelAvailable: Bool { backend.isLinked }
    var isPaired: Bool { backend.hasPairingRecord }

    func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws {
        guard isTunnelAvailable else { throw DeviceInstallError.unavailable }
        guard isPaired else { throw DeviceInstallError.notPaired }
        guard !installing else { throw DeviceInstallError.busy }
        installing = true
        defer { installing = false }

        let target = address() // Don't probe one address and install on another.
        progress(0, "Checking pairing")
        do {
            try Task.checkCancellation()
            _ = try await backend.check(address: target)
            try Task.checkCancellation()
        } catch {
            throw DeviceInstallError.preflightFailure(error.localizedDescription)
        }
        do {
            try await backend.install(signedIPA, address: target, progress: progress)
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
        case .notPaired: return "No pairing record. Pair this iPhone in Settings → Installing first."
        case .busy: return "A device installation is already running."
        case let .preflightFailure(reason): return "The device check failed before upload: \(reason)"
        case let .outcomeUnknown(reason): return "The install response was interrupted. Check the device before retrying: \(reason)"
        }
    }
}
