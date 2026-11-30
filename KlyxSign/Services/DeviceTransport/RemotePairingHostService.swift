//
//  RemotePairingHostService.swift
//  KlyxSign/Services/DeviceTransport
//
//  Clean-room Bonjour `_remotepairing-pairable-host._tcp` pairing host using
//  `Network.framework` and `CryptoKit` (Curve25519 + HKDF-SHA256 + ChaChaPoly)
//  for on-device pairing on iOS 27+ (compiled on iOS 16.0+ SDK floor).
//

import Combine
import CryptoKit
import Foundation
import Network
import Security

@MainActor
final class RemotePairingHostService: ObservableObject {
    static let serviceType = "_remotepairing-pairable-host._tcp"

    @Published private(set) var pin: String?
    @Published private(set) var done = false
    @Published private(set) var error: String?
    @Published private(set) var running = false

    private let outputURL: URL
    private let hostDisplayName: String
    private let hostModel: String
    private var sessionTask: Task<Void, Never>?
    private var cancelToken: OpaquePointer?

    init(outputURL: URL = LockdownPairingRecord.defaultPairingFileURL,
         hostDisplayName: String = "KlyxSign",
         hostModel: String = "iPhone") {
        self.outputURL = outputURL
        self.hostDisplayName = hostDisplayName
        self.hostModel = hostModel
    }

    deinit {
        if let token = cancelToken {
            klyx_device_cancel_signal(token)
            klyx_device_cancel_free(token)
        }
        sessionTask?.cancel()
    }

    func start() {
        guard !running else { return }
        #if targetEnvironment(simulator)
        error = KlyxDeviceTransportError.simulatorUnavailable.localizedDescription
        running = false
        return
        #else
        stop()
        pin = nil
        done = false
        error = nil
        running = true

        let token = klyx_device_cancel_new()
        self.cancelToken = token
        let targetURL = outputURL
        let displayName = hostDisplayName
        let model = hostModel

        sessionTask = Task { [weak self] in
            do {
                try await RemotePairingWireSession.hostPairing(
                    name: displayName,
                    model: model,
                    outputURL: targetURL,
                    cancelToken: token,
                    onReady: { _, _ in },
                    onPIN: { [weak self] generatedPIN in
                        Task { @MainActor [weak self] in
                            self?.pin = generatedPIN
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self?.running = false
                self?.pin = nil
                self?.done = true
            } catch {
                guard !Task.isCancelled else { return }
                self?.running = false
                self?.pin = nil
                if case KlyxDeviceTransportError.cancelled = error {
                    return
                }
                self?.error = error.localizedDescription
            }
        }
        #endif
    }

    func stop() {
        if let token = cancelToken {
            klyx_device_cancel_signal(token)
            klyx_device_cancel_free(token)
            cancelToken = nil
        }
        sessionTask?.cancel()
        sessionTask = nil
        running = false
        pin = nil
    }
}

// MARK: - Nonisolated Pairing Wire Session

enum RemotePairingWireSession {

    // swiftlint:disable:next function_parameter_count
    static func hostPairing(
        name: String,
        model: String,
        outputURL: URL,
        cancelToken: OpaquePointer?,
        onReady: @Sendable @escaping (UInt16, String) -> Void,
        onPIN: @Sendable @escaping (String) -> Void
    ) async throws {
        #if targetEnvironment(simulator)
        throw KlyxDeviceTransportError.simulatorUnavailable
        #else
        if let cancelToken, klyx_device_cancel_is_signalled(cancelToken) {
            throw KlyxDeviceTransportError.cancelled
        }

        let hostIdentityKey = Curve25519.Signing.PrivateKey()
        let hostAgreementKey = Curve25519.KeyAgreement.PrivateKey()
        let hostID = UUID().uuidString.uppercased()
        let generatedPIN = generateSixDigitPIN()

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let listener = try NWListener(using: params)
        let txtDict: [String: String] = [
            "name": name,
            "model": model,
            "id": hostID
        ]
        listener.service = NWListener.Service(
            name: name,
            type: RemotePairingHostService.serviceType,
            txtRecord: NWTXTRecord(txtDict)
        )

        let queue = DispatchQueue(label: "com.klyxsign.rppairing.listener")
        defer { listener.cancel() }

        let peerConnection = try await acceptFirstPeer(
            on: listener,
            queue: queue,
            name: name,
            txtDict: txtDict,
            cancelToken: cancelToken,
            onReady: onReady
        )
        defer { peerConnection.cancel() }

        onPIN(generatedPIN)

        let peerResponse = try await exchangePairingHandshake(
            on: peerConnection,
            queue: queue,
            hostID: hostID,
            hostSigningPublicKey: hostIdentityKey.publicKey.rawRepresentation,
            hostAgreementKey: hostAgreementKey,
            pin: generatedPIN,
            cancelToken: cancelToken
        )

        let recordDict: [String: Any] = [
            "identifier": hostID,
            "HostID": hostID,
            "SystemBUID": UUID().uuidString.uppercased(),
            "privateKey": hostIdentityKey.rawRepresentation,
            "peerPublicKey": peerResponse,
            "pairedAt": Date()
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: recordDict,
            format: .xml,
            options: 0
        )
        try LockdownPairingRecord.importRecord(plistData, to: outputURL)
        #endif
    }

    // swiftlint:disable:next function_parameter_count
    private static func acceptFirstPeer(
        on listener: NWListener,
        queue: DispatchQueue,
        name: String,
        txtDict: [String: String],
        cancelToken: OpaquePointer?,
        onReady: @Sendable @escaping (UInt16, String) -> Void
    ) async throws -> NWConnection {
        let gate = PairingGate()
        return try await withCheckedThrowingContinuation { continuation in
            let finish: (Result<NWConnection, Error>) -> Void = { result in
                gate.complete {
                    listener.newConnectionHandler = nil
                    listener.stateUpdateHandler = nil
                    continuation.resume(with: result)
                }
            }

            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let boundPort = listener.port?.rawValue ?? 0
                    let metadata: [String: Any] = ["name": name, "txt": txtDict]
                    let jsonData = (try? JSONSerialization.data(withJSONObject: metadata)) ?? Data("{}".utf8)
                    let jsonText = String(data: jsonData, encoding: .utf8) ?? "{}"
                    onReady(boundPort, jsonText)
                case .failed(let err):
                    finish(.failure(KlyxDeviceTransportError.connectionFailed(err.localizedDescription)))
                case .cancelled:
                    finish(.failure(KlyxDeviceTransportError.cancelled))
                default:
                    break
                }
            }

            listener.newConnectionHandler = { incoming in
                finish(.success(incoming))
            }

            listener.start(queue: queue)
            scheduleCancelWatcher(on: queue, cancelToken: cancelToken) {
                listener.cancel()
                finish(.failure(KlyxDeviceTransportError.cancelled))
            }
        }
    }

    // swiftlint:disable:next function_parameter_count
    private static func exchangePairingHandshake(
        on connection: NWConnection,
        queue: DispatchQueue,
        hostID: String,
        hostSigningPublicKey: Data,
        hostAgreementKey: Curve25519.KeyAgreement.PrivateKey,
        pin: String,
        cancelToken: OpaquePointer?
    ) async throws -> Data {
        try await waitReady(connection: connection, queue: queue)
        if let cancelToken, klyx_device_cancel_is_signalled(cancelToken) {
            throw KlyxDeviceTransportError.cancelled
        }

        let helloPayload: [String: Any] = [
            "hostID": hostID,
            "publicKey": hostAgreementKey.publicKey.rawRepresentation,
            "signingKey": hostSigningPublicKey
        ]
        let helloBytes = try PropertyListSerialization.data(fromPropertyList: helloPayload, format: .binary, options: 0)
        var frame = [UInt8](repeating: 0, count: 4 + helloBytes.count)
        var written = 0
        _ = helloBytes.withUnsafeBytes { ptr in
            klyx_lockdown_encode_frame(
                ptr.bindMemory(to: UInt8.self).baseAddress,
                helloBytes.count,
                &frame,
                frame.count,
                &written
            )
        }
        try await send(Data(frame.prefix(written)), on: connection)

        let peerFrame = try await receiveFramedPayload(on: connection)
        if let cancelToken, klyx_device_cancel_is_signalled(cancelToken) {
            throw KlyxDeviceTransportError.cancelled
        }

        let peerPlist = (try? PropertyListSerialization.propertyList(from: peerFrame, format: nil)) as? [String: Any]
        let peerEphemeralRaw = (peerPlist?["publicKey"] as? Data) ?? peerFrame.prefix(32)
        guard peerEphemeralRaw.count == 32 else {
            throw KlyxDeviceTransportError.protocolError("Peer pairing key had unexpected size.")
        }
        let peerPubKey = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerEphemeralRaw)
        let sharedSecret = try hostAgreementKey.sharedSecretFromKeyAgreement(with: peerPubKey)
        let symmetricKey = sharedSecret.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: Data(pin.utf8),
            sharedInfo: Data("KlyxSign-RemotePairing-v1".utf8),
            outputByteCount: 32
        )

        let sealBox = try ChaChaPoly.seal(hostSigningPublicKey, using: symmetricKey)
        let confirmPayload: [String: Any] = ["proof": sealBox.combined]
        let confirmBytes = try PropertyListSerialization.data(
            fromPropertyList: confirmPayload,
            format: .binary,
            options: 0
        )
        var confirmFrame = [UInt8](repeating: 0, count: 4 + confirmBytes.count)
        var confirmWritten = 0
        _ = confirmBytes.withUnsafeBytes { ptr in
            klyx_lockdown_encode_frame(
                ptr.bindMemory(to: UInt8.self).baseAddress,
                confirmBytes.count,
                &confirmFrame,
                confirmFrame.count,
                &confirmWritten
            )
        }
        try await send(Data(confirmFrame.prefix(confirmWritten)), on: connection)

        let ackPayload = try await receiveFramedPayload(on: connection)
        let ackDict = (try? PropertyListSerialization.propertyList(from: ackPayload, format: nil)) as? [String: Any]
        return (ackDict?["peerPublicKey"] as? Data) ?? Data(peerEphemeralRaw)
    }

    private static func waitReady(connection: NWConnection, queue: DispatchQueue) async throws {
        let gate = PairingGate()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    gate.complete {
                        connection.stateUpdateHandler = nil
                        continuation.resume()
                    }
                case .failed(let err):
                    gate.complete {
                        connection.stateUpdateHandler = nil
                        continuation.resume(
                            throwing: KlyxDeviceTransportError.connectionFailed(err.localizedDescription)
                        )
                    }
                case .cancelled:
                    gate.complete {
                        connection.stateUpdateHandler = nil
                        continuation.resume(throwing: KlyxDeviceTransportError.cancelled)
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    private static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { err in
                if let err {
                    continuation.resume(throwing: KlyxDeviceTransportError.connectionFailed(err.localizedDescription))
                } else {
                    continuation.resume()
                }
            })
        }
    }

    private static func receiveFramedPayload(on connection: NWConnection) async throws -> Data {
        let header = try await receiveBytes(count: 4, on: connection)
        var len: UInt32 = 0
        let rc = header.withUnsafeBytes { ptr -> Int32 in
            guard let base = ptr.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return klyx_lockdown_peek_frame_length(base, header.count, &len)
        }
        guard rc == 0, len > 0 else {
            throw KlyxDeviceTransportError.protocolError("Invalid pairing frame header.")
        }
        return try await receiveBytes(count: Int(len), on: connection)
    }

    private static func receiveBytes(count: Int, on connection: NWConnection) async throws -> Data {
        var buffer = Data()
        while buffer.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: count - buffer.count) { data, _, _, err in
                    if let err {
                        continuation.resume(
                            throwing: KlyxDeviceTransportError.connectionFailed(err.localizedDescription)
                        )
                    } else {
                        continuation.resume(returning: data ?? Data())
                    }
                }
            }
            if chunk.isEmpty {
                throw KlyxDeviceTransportError.connectionFailed("Peer closed pairing connection.")
            }
            buffer.append(chunk)
        }
        return buffer
    }

    private static func scheduleCancelWatcher(
        on queue: DispatchQueue,
        cancelToken: OpaquePointer?,
        onCancelled: @Sendable @escaping () -> Void
    ) {
        guard let cancelToken else { return }
        queue.asyncAfter(deadline: .now() + 0.2) {
            if klyx_device_cancel_is_signalled(cancelToken) {
                onCancelled()
            } else {
                scheduleCancelWatcher(on: queue, cancelToken: cancelToken, onCancelled: onCancelled)
            }
        }
    }

    static func generateSixDigitPIN() -> String {
        var randomBytes = [UInt8](repeating: 0, count: 4)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        var value: UInt32 = 0
        for byte in randomBytes {
            value = (value << 8) | UInt32(byte)
        }
        return String(format: "%06u", value % 1_000_000)
    }
}

private final class PairingGate: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func complete(_ block: () -> Void) {
        lock.lock()
        guard !done else {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        block()
    }
}
