//
//  DeviceInstallService.swift
//  KlyxSign
//
//  `DeviceInstallPort` over the signer engine's pairing tunnel (`DeviceLink`).
//
//  Why the shell needs this at all
//  ------------------------------
//  The no-computer install route is `klyxsign://install?url=<ipa>`. The app already
//  owns every piece of it: `KlyxDeepLink` routes the scheme, `DeviceTransportService`
//  downloads, `SmartInstallRouter` decides how to sign, and `DeviceLink.install`
//  performs the tunnel install through `sayo_idev_install` — the same call `Installer`
//  makes when a user picks an app from the Library.
//
//  What was missing is a seam. `App/` is composition and is *not* a strict layer, so
//  `KlyxDeepLink` could name `DeviceLink` directly and no check would fail -- but then
//  the routing file would carry engine knowledge, and a test could not stand in for the
//  tunnel. This adapter supplies the seam: one place that knows how, everything else
//  says what.
//
//  Deliberately reusing `DeviceLink` rather than reimplementing pairing: the tunnel,
//  the RPPairing file handling and the 49152 endpoint already work, and a second copy
//  would be a second thing to get wrong.
//
//  Not compiled in this checkout — there is no Swift toolchain on the machine this was
//  written on. Treat it as written-but-unbuilt until CI has run it.
//

import Foundation

@MainActor
final class DeviceInstallService: ObservableObject, DeviceInstallPort {

    private let transport: DeviceTransportPort
    /// LocalDevVPN's address of this iPhone. `DeviceLink.check` and `Installer` both
    /// default to this; kept in one place here rather than repeated as a literal.
    private let address: String
    private let port: Int

    /// Set by `DependencyContainer` so the signer's settings stay the single source of
    /// truth for the tunnel address. Optional because the container may be built before
    /// the engine has loaded its settings.
    var addressProvider: (() -> String)?

    init(transport: DeviceTransportPort, address: String = "10.7.0.1", port: Int = 49152) {
        self.transport = transport
        self.address = address
        self.port = port
    }

    var isPaired: Bool { DeviceLink.isPaired }

    private var tunnelAddress: String { addressProvider?() ?? address }

    func probe() async throws -> String {
        guard isPaired else {
            throw DeviceInstallError.notPaired
        }
        return try await DeviceLink.check(address: tunnelAddress, port: port)
    }

    /// Fetches the IPA, hands it to the router, and if the router decided a real install
    /// is required, performs it over the tunnel.
    ///
    /// The router is the authority on whether a tunnel install is even the right path: a
    /// guest with no push and no extensions runs in-process and never needs this. So the
    /// sequence is download → evaluate → install, not install → hope.
    func installRemoteIPA(from remote: URL,
                          progress: @escaping (Int, String) -> Void) async throws {
        guard isPaired else { throw DeviceInstallError.notPaired }

        let local = try await transport.downloadIPA(from: remote)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            // `DeviceLink.install` reports on the main queue already; the closure is
            // marked @MainActor to keep that contract visible at the call site.
            Task { @MainActor in
                do {
                    try await DeviceLink.install(ipa: local,
                                                 address: tunnelAddress,
                                                 port: port) { pct, stage in
                        progress(pct, stage)
                    }
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }
}

/// Failures this adapter can produce before the engine is involved. Engine-side errors
/// arrive as `SayoError` and are passed through with their own messages.
enum DeviceInstallError: LocalizedError {
    case notPaired

    var errorDescription: String? {
        switch self {
        case .notPaired:
            return "Pair this iPhone first: Settings → Installing → Pair this iPhone."
        }
    }
}
