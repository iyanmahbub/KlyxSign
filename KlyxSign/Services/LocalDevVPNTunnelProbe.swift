import Foundation
import KlyxShared
import Network

/// Probes the known RPPairing TCP endpoint without sending credentials or protocol data.
/// A successful connect proves reachability only; pairing and install services still run
/// their own authenticated checks.
final class LocalDevVPNTunnelProbe {
    static func probe(address: String,
                      port: UInt16,
                      timeout: TimeInterval = 2.5) async -> DeviceTunnelProbeResult {
        let endpoint = "\(address):\(port)"
        guard let networkPort = NWEndpoint.Port(rawValue: port), !address.isEmpty else {
            return .unreachable(endpoint: endpoint, reason: "The tunnel endpoint is invalid.")
        }

        let connection = NWConnection(host: NWEndpoint.Host(address), port: networkPort, using: .tcp)
        let queue = DispatchQueue(label: "com.klyxsign.pairing.tunnel-probe")
        let gate = ProbeCompletionGate()

        return await withCheckedContinuation { continuation in
            let finish: (DeviceTunnelProbeResult) -> Void = { result in
                gate.resolve {
                    connection.stateUpdateHandler = nil
                    connection.cancel()
                    continuation.resume(returning: result)
                }
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.connected(endpoint: endpoint))
                case .failed(let error):
                    finish(.unreachable(endpoint: endpoint, reason: error.localizedDescription))
                case .cancelled:
                    finish(.unreachable(endpoint: endpoint, reason: "The tunnel probe was cancelled."))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + max(0.1, timeout)) {
                finish(.unreachable(endpoint: endpoint,
                                    reason: "Connection timed out. Connect LocalDevVPN and allow Local Network access."))
            }
        }
    }
}

private final class ProbeCompletionGate {
    private let lock = NSLock()
    private var resolved = false

    func resolve(_ action: () -> Void) {
        lock.lock()
        guard !resolved else {
            lock.unlock()
            return
        }
        resolved = true
        lock.unlock()
        action()
    }
}
