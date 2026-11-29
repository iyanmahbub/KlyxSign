//
//  DeviceInstallService.swift
//  KlyxSign
//
//  `DeviceInstallPort` over the signer engine's pairing tunnel (`DeviceLink`).
//
//  Why the shell needs this at all
//  ------------------------------
//  The optional tunnel route is `klyxsign://install?url=<ipa>&tunnel=1`. The app has
//  the routing and adapter code, but the default build links `SayoIdevStubs.c`, so the
//  route is rejected before downloading unless `KLYX_IDEV` and the Rust static library
//  are both configured. `DeviceLink.install` then shares the engine API used by
//  `Installer`; that tunnel-enabled configuration is not validated here.
//
//  THE SEQUENCE, AND WHY THE ROUTER IS IN IT
//  -----------------------------------------
//  `installRemoteIPA` is "download → evaluate → install", not "install → hope":
//  `SmartInstallRouter` is the authority on whether a SpringBoard install is even the
//  right path. An app with no push and no extensions runs in-process and never needs
//  the tunnel; force-installing it would contradict the routing policy the confirm
//  sheet enforces. Container candidates come back as `.runsInContainer` so the caller
//  can hand them to the ordinary flow. SpringBoard candidates are signed first
//  (the tunnel expects a signed IPA — `SpringBoardInstallService` follows the same
//  sign-then-install order) and then delivered over the tunnel.
//
//  Reuses the vendored `DeviceLink` and pairing-file handling rather than cloning the
//  protocol. Their runtime behavior is not claimed until the Rust library is linked and
//  a tunnel-enabled build is validated on supported devices.
//
//  NOTE ON THE TUNNEL ITSELF: `sayo_idev_*` links against `SayoIdevStubs.c` in the
//  default build (Engines/KlyxIdev's Rust staticlib is not built by XcodeGen), so
//  every tunnel entry point fails with a clear message until `libsayoidev.a` is
//  produced and linked. See Engines/README.md.
//

import Foundation

@MainActor
final class DeviceInstallService: ObservableObject, DeviceInstallPort {

    private let transport: DeviceTransportPort
    /// Signs SpringBoard candidates before the tunnel upload. Injected rather than
    /// fetched so a preview or a test can stand in for the engine.
    private let signing: SigningEnginePort?
    /// Configured tunnel address for a tunnel-enabled build. Its reachability is not
    /// inferred from the value and must be validated on the target device/network.
    private let address: String
    private let port: Int

    /// Set by `DependencyContainer` so the signer's settings stay the single source of
    /// truth for the tunnel address. Optional because the container may be built before
    /// the engine has loaded its settings.
    var addressProvider: (() -> String)?

    init(transport: DeviceTransportPort,
         signing: SigningEnginePort? = nil,
         address: String = "10.7.0.1",
         port: Int = 49152) {
        self.transport = transport
        self.signing = signing
        self.address = address
        self.port = port
    }

    static var pairingTunnelAvailableInThisBuild: Bool {
        #if KLYX_IDEV
        true
        #else
        false
        #endif
    }

    var isTunnelAvailable: Bool { Self.pairingTunnelAvailableInThisBuild }
    var isPaired: Bool { DeviceLink.isPaired }

    private var tunnelAddress: String { addressProvider?() ?? address }

    func probe() async throws -> String {
        guard isTunnelAvailable else { throw DeviceInstallError.tunnelUnavailableInBuild }
        guard isPaired else {
            throw DeviceInstallError.notPaired
        }
        return try await DeviceLink.check(address: tunnelAddress, port: port)
    }

    /// Fetches the IPA, routes it, and installs over the tunnel only when the router
    /// decided a real install is required.
    func installRemoteIPA(from remote: URL,
                          progress: @escaping (Int, String) -> Void) async throws -> TunnelInstallOutcome {
        guard isTunnelAvailable else { throw DeviceInstallError.tunnelUnavailableInBuild }
        guard isPaired else { throw DeviceInstallError.notPaired }

        progress(5, "Downloading")
        let local = try await transport.downloadIPA(from: remote)

        progress(20, "Routing")
        let plan = try SmartInstallRouter.plan(for: local)
        guard plan.mode == .springboard else {
            return .runsInContainer(localIPA: local, displayName: plan.displayName)
        }

        guard let signing else {
            throw SigningUnavailable.noCertificate("This build has no signing engine wired.")
        }
        progress(30, "Signing")
        let signed = try await signing.sign(ipa: local)

        progress(60, "Installing")
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // `DeviceLink.install` reports on the main queue already; the closure is
            // marked @MainActor to keep that contract visible at the call site.
            Task { @MainActor in
                do {
                    try await DeviceLink.install(ipa: signed,
                                                 address: self.tunnelAddress,
                                                 port: self.port) { percent, stage in
                        progress(percent, stage)
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        return .installed(message: "Installed over the pairing tunnel.")
    }
}

/// Failures this adapter can produce before the engine is involved. Engine-side errors
/// arrive as `SayoError` and are passed through with their own messages.
enum DeviceInstallError: LocalizedError {
    case tunnelUnavailableInBuild
    case notPaired

    var errorDescription: String? {
        switch self {
        case .tunnelUnavailableInBuild:
            return "This build does not include the pairing tunnel (libsayoidev). Over-the-air installation may still work with a compatible profile and install method."
        case .notPaired:
            return "Pair this iPhone first: Settings → Installing → Pair this iPhone."
        }
    }
}
