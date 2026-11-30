//
//  LockdownStreamConnection.swift
//  KlyxSign/Services/DeviceTransport
//
//  Length-prefixed Lockdown XML plist and raw AFC TCP/TLS stream over
//  Apple `Network.framework` (`NWConnection`).
//

import Foundation
import Network

final class LockdownStreamConnection: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue

    init(host: String, port: UInt16, tlsOptions: NWProtocolTLS.Options? = nil) throws {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw KlyxDeviceTransportError.connectionFailed("Invalid host or port (\(host):\(port)).")
        }
        let params: NWParameters
        if let tlsOptions {
            params = NWParameters(tls: tlsOptions, tcp: NWProtocolTCP.Options())
        } else {
            params = NWParameters.tcp
        }
        self.connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        self.queue = DispatchQueue(label: "com.klyxsign.lockdown.conn.\(UUID().uuidString)")
    }

    func connect(timeoutSeconds: TimeInterval = 8.0) async throws {
        let gate = OnceGate()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let finish: (Result<Void, Error>) -> Void = { result in
                gate.runOnce {
                    self.connection.stateUpdateHandler = nil
                    continuation.resume(with: result)
                }
            }
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .failed(let error):
                    self.connection.cancel()
                    finish(.failure(KlyxDeviceTransportError.connectionFailed(error.localizedDescription)))
                case .cancelled:
                    finish(.failure(KlyxDeviceTransportError.cancelled))
                default:
                    break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + max(0.5, timeoutSeconds)) {
                self.connection.cancel()
                finish(.failure(KlyxDeviceTransportError.connectionFailed("Connection timed out.")))
            }
        }
    }

    func close() {
        connection.cancel()
    }

    func sendAll(_ data: Data) async throws {
        guard !data.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(
                        throwing: KlyxDeviceTransportError.connectionFailed(error.localizedDescription)
                    )
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receiveExact(_ length: Int) async throws -> Data {
        var accumulated = Data()
        accumulated.reserveCapacity(length)
        while accumulated.count < length {
            let needed = length - accumulated.count
            let chunk = try await receiveOnce(minBytes: 1, maxBytes: needed)
            if chunk.isEmpty {
                throw KlyxDeviceTransportError.connectionFailed("Peer closed stream unexpectedly.")
            }
            accumulated.append(chunk)
        }
        return accumulated
    }

    private func receiveOnce(minBytes: Int, maxBytes: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: minBytes, maximumLength: maxBytes) { data, _, isComplete, error in
                if let error {
                    continuation.resume(
                        throwing: KlyxDeviceTransportError.connectionFailed(error.localizedDescription)
                    )
                    return
                }
                if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: Data())
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    func sendPlist(_ dictionary: [String: Any]) async throws {
        let payload = try PropertyListSerialization.data(
            fromPropertyList: dictionary,
            format: .xml,
            options: 0
        )
        var framed = [UInt8](repeating: 0, count: 4 + payload.count)
        var written = 0
        let status = payload.withUnsafeBytes { rawPtr -> Int32 in
            let base = rawPtr.bindMemory(to: UInt8.self).baseAddress
            return klyx_lockdown_encode_frame(base, payload.count, &framed, framed.count, &written)
        }
        guard status == 0, written == framed.count else {
            throw KlyxDeviceTransportError.protocolError("Plist frame exceeds maximum size.")
        }
        try await sendAll(Data(framed))
    }

    func receivePlist() async throws -> [String: Any] {
        let header = try await receiveExact(4)
        var payloadLen: UInt32 = 0
        let peekStatus = header.withUnsafeBytes { rawPtr -> Int32 in
            guard let base = rawPtr.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return klyx_lockdown_peek_frame_length(base, header.count, &payloadLen)
        }
        guard peekStatus == 0, payloadLen > 0 else {
            throw KlyxDeviceTransportError.protocolError("Malformed Lockdown frame header.")
        }
        let body = try await receiveExact(Int(payloadLen))
        let plist = try PropertyListSerialization.propertyList(from: body, options: [], format: nil)
        guard let dictionary = plist as? [String: Any] else {
            throw KlyxDeviceTransportError.protocolError("Expected dictionary plist response.")
        }
        return dictionary
    }
}

private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var fired = false

    func runOnce(_ action: () -> Void) {
        lock.lock()
        guard !fired else {
            lock.unlock()
            return
        }
        fired = true
        lock.unlock()
        action()
    }
}
