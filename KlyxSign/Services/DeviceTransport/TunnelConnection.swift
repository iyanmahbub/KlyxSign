//
//  TunnelConnection.swift
//  KlyxSign
//
//  One TCP connection through the LocalDevVPN pairing tunnel.
//
//  The tunnel model
//  ---------------
//  LocalDevVPN installs a VPN whose routes capture the 10.7.0.0/16 range and
//  redirect each connection to the *device's own* loopback: a connection to
//  10.7.0.1:62078 is delivered to the phone's lockdown socket, and a connection
//  to 10.7.0.1:<servicePort> is delivered to whichever service lockdown handed
//  out that port for. That is why one (address, port) pair names one device
//  service and nothing else: there is no multiplexing, no proxy handshake and
//  no second negotiation layer on our side of the wire.
//
//  What this file is responsible for
//  --------------------------------
//  * `async/await` over `NWConnection`, with a deterministic timeout on every
//    operation. Network.framework's completion handlers fire zero or one time
//    depending on the path, and a caller that assumes exactly once hangs a
//    background thread forever; every continuation here is guarded by a gate so
//    the deadline and the network race for a single resolution.
//  * TLS, negotiated at connection start (see `upgradeTLS` for why that is the
//    only shape Network.framework offers). The policy — pin the peer to the
//    stored `DeviceCertificate`, present our host identity — lives in
//    `TunnelSecurity.swift`; this file enforces it and reports what it saw.
//
//  Nothing here knows about lockdown, pairing records or IPAs. It moves bytes,
//  securely or not, and reports failures precisely.
//

import Foundation
import Network
import Security

final class TunnelConnection {

    /// How long a dial may take before we call the tunnel unreachable.
    static let defaultConnectTimeout: TimeInterval = 5

    /// Per-operation budget for a single send or receive.
    static let defaultTimeout: TimeInterval = 10

    /// Largest single read we ask the framework for. Framing layers above impose
    /// their own limits on top of this.
    static let maximumReceiveBytes = 1 << 20

    let endpoint: TunnelEndpoint

    private let queue: DispatchQueue
    private let lock = NSLock()
    private var connection: NWConnection?
    private var cancelled = false
    private var configuration: TunnelTLSConfiguration?

    init(endpoint: TunnelEndpoint,
         queueLabel: String = "com.klyxsign.devicetransport.tunnel") {
        self.endpoint = endpoint
        self.queue = DispatchQueue(label: queueLabel)
    }

    /// Adopts a connection that a listener already accepted.
    ///
    /// The pairable-host role is the one place where the *device* dials us, so
    /// the connection exists before this type does. The listener has already
    /// started it on `queue`; we take ownership of the I/O half only.
    init(adopting accepted: NWConnection,
         endpoint: TunnelEndpoint,
         queue: DispatchQueue) {
        self.endpoint = endpoint
        self.queue = queue
        self.connection = accepted
    }

    // MARK: Lifecycle

    /// Opens a plaintext tunnel connection.
    func connect(timeout: TimeInterval = TunnelConnection.defaultConnectTimeout) async throws {
        try await connect(tls: nil, timeout: timeout)
    }

    /// Opens the endpoint, negotiating TLS first when a configuration is given.
    func connect(tls: TunnelTLSConfiguration?,
                 timeout: TimeInterval = TunnelConnection.defaultConnectTimeout) async throws {
        guard endpoint.isValid else { throw TunnelError.invalidEndpoint(endpoint.description) }
        guard let port = NWEndpoint.Port(rawValue: endpoint.port) else {
            throw TunnelError.invalidEndpoint(endpoint.description)
        }
        lock.lock()
        cancelled = false
        lock.unlock()

        let journal = PeerVerificationJournal()
        let parameters = try Self.makeParameters(tls: tls, connectTimeout: timeout, journal: journal)
        let nwConnection = NWConnection(host: NWEndpoint.Host(endpoint.host),
                                        port: port,
                                        using: parameters)
        let connectionQueue = queue
        let target = endpoint.description

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = TunnelResolutionGate()
            let finish: (Result<Void, Error>) -> Void = { result in
                gate.resolve {
                    nwConnection.stateUpdateHandler = nil
                    switch result {
                    case .success:
                        self.store(nwConnection, tls: tls)
                        continuation.resume()
                    case .failure(let error):
                        nwConnection.cancel()
                        continuation.resume(throwing: Self.decorate(error, journal: journal))
                    }
                }
            }

            nwConnection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    finish(.success(()))
                case .waiting:
                    // The path may still become viable. The deadline below is the
                    // authority on when to give up, not the first waiting state.
                    break
                case .failed(let error):
                    finish(.failure(TunnelError.connectionFailed(error.localizedDescription)))
                case .cancelled:
                    finish(.failure(TunnelError.cancelled))
                case .setup, .preparing:
                    break
                @unknown default:
                    break
                }
            }
            nwConnection.start(queue: connectionQueue)
            connectionQueue.asyncAfter(deadline: .now() + Self.clamp(timeout)) {
                finish(.failure(TunnelError.timedOut("connecting to \(target)")))
            }
        }
    }

    /// Re-dials the same endpoint with TLS.
    ///
    /// Deliberately a re-dial, not an in-place upgrade: Network.framework
    /// negotiates TLS when a connection *starts* and cannot retrofit it onto a
    /// stream that already carried plaintext bytes. Every place this transport
    /// needs TLS — a service port that answered `EnableServiceSSL`, the pairing
    /// service itself — is a fresh connection to a port that has not been used in
    /// plaintext, so a re-dial is both correct and the only shape offered.
    func upgradeTLS(_ tls: TunnelTLSConfiguration,
                    timeout: TimeInterval = TunnelConnection.defaultConnectTimeout) async throws {
        cancel()
        try await connect(tls: tls, timeout: timeout)
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let current = connection
        connection = nil
        lock.unlock()
        current?.stateUpdateHandler = nil
        current?.cancel()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    /// The configuration in force, so callers can tell a pinned session from a
    /// plaintext one.
    var tlsConfiguration: TunnelTLSConfiguration? {
        lock.lock()
        defer { lock.unlock() }
        return configuration
    }

    // MARK: I/O

    func send(_ data: Data, timeout: TimeInterval = TunnelConnection.defaultTimeout) async throws {
        let nwConnection = try activeConnection()
        guard !data.isEmpty else { return }
        let target = endpoint.description
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let gate = TunnelResolutionGate()
            nwConnection.send(content: data, completion: .contentProcessed { error in
                gate.resolve {
                    if let error {
                        continuation.resume(throwing: TunnelError.connectionFailed(error.localizedDescription))
                    } else {
                        continuation.resume()
                    }
                }
            })
            queue.asyncAfter(deadline: .now() + Self.clamp(timeout)) {
                gate.resolve {
                    continuation.resume(throwing: TunnelError.timedOut("sending to \(target)"))
                }
            }
        }
    }

    /// Reads whatever is available, up to `maximum` bytes. Returns at least one
    /// byte or throws; an empty read means the peer closed the stream.
    func receive(maximum: Int = TunnelConnection.maximumReceiveBytes,
                 timeout: TimeInterval = TunnelConnection.defaultTimeout) async throws -> Data {
        let nwConnection = try activeConnection()
        let limit = max(1, maximum)
        let target = endpoint.description
        return try await withCheckedThrowingContinuation { continuation in
            let gate = TunnelResolutionGate()
            nwConnection.receive(minimumIncompleteLength: 1, maximumLength: limit) { data, _, isComplete, error in
                gate.resolve {
                    if let error {
                        continuation.resume(throwing: TunnelError.connectionFailed(error.localizedDescription))
                        return
                    }
                    if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                        return
                    }
                    continuation.resume(throwing: isComplete ? TunnelError.connectionClosed
                                                             : TunnelError.connectionFailed("empty read"))
                }
            }
            queue.asyncAfter(deadline: .now() + Self.clamp(timeout)) {
                gate.resolve {
                    continuation.resume(throwing: TunnelError.timedOut("receiving from \(target)"))
                }
            }
        }
    }

    /// Reads exactly `count` bytes, looping over short reads. `timeout` is the
    /// budget for the whole operation, not per chunk.
    func receiveExactly(_ count: Int,
                        timeout: TimeInterval = TunnelConnection.defaultTimeout) async throws -> Data {
        guard count >= 0 else { throw TunnelError.invalidEndpoint("negative read length") }
        var buffer = Data(capacity: count)
        let deadline = Date().addingTimeInterval(Self.clamp(timeout))
        while buffer.count < count {
            try Task.checkCancellation()
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw TunnelError.timedOut("reading \(count) bytes from \(endpoint.description)")
            }
            let chunk = try await receive(maximum: count - buffer.count, timeout: remaining)
            buffer.append(chunk)
        }
        return buffer
    }

    // MARK: Internals

    private func activeConnection() throws -> NWConnection {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw TunnelError.cancelled }
        guard let connection else {
            throw TunnelError.connectionFailed("the tunnel is not connected")
        }
        return connection
    }

    private func store(_ connection: NWConnection, tls: TunnelTLSConfiguration?) {
        lock.lock()
        self.connection = connection
        self.configuration = tls
        lock.unlock()
    }

    private static func clamp(_ timeout: TimeInterval) -> TimeInterval {
        guard timeout.isFinite, timeout > 0 else { return defaultTimeout }
        return timeout
    }

    /// Attaches the verification block's finding to an otherwise opaque TLS
    /// failure, because the block has no channel back to the caller.
    private static func decorate(_ error: Error, journal: PeerVerificationJournal) -> Error {
        guard let note = journal.finding else { return error }
        return TunnelError.tlsFailed("\(error.localizedDescription) (\(note))")
    }

    private static func makeParameters(tls: TunnelTLSConfiguration?,
                                       connectTimeout: TimeInterval,
                                       journal: PeerVerificationJournal) throws -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = Int(clamp(connectTimeout).rounded(.up))
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30

        guard let tls else {
            return NWParameters(tls: nil, tcp: tcp)
        }

        let options = NWProtocolTLS.Options()
        let protocolOptions = options.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(protocolOptions,
                                                          TunnelTLSConfiguration.minimumTLSVersion)

        if let serverName = tls.serverName, !serverName.isEmpty {
            sec_protocol_options_set_tls_server_name(protocolOptions, serverName)
        }

        if let identity = tls.localIdentity {
            guard let secIdentity = identity.secIdentity else {
                // Fail here rather than dialling without the client certificate
                // and reporting a confusing handshake alert later.
                throw TunnelError.missingIdentity("the stored certificate and key do not form "
                                                  + "a usable sec_identity_t")
            }
            sec_protocol_options_set_local_identity(protocolOptions, secIdentity)
        }

        let verifyQueue = DispatchQueue(label: "com.klyxsign.devicetransport.tls-verify")
        sec_protocol_options_set_verify_block(protocolOptions, { _, secTrust, complete in
            Self.verifyPeer(secTrust: secTrust,
                            expected: tls.expectedPeer,
                            journal: journal,
                            complete: complete)
        }, verifyQueue)

        return NWParameters(tls: options, tcp: tcp)
    }

    /// Decides whether the peer is the phone we paired with.
    ///
    ///   * With a stored `DeviceCertificate` the leaf must match it exactly.
    ///     System trust is not consulted: pairing certificates are device-local
    ///     and self-signed, so a chain that validates is not evidence of anything.
    ///   * Without one — a first-contact probe of a tunnel we hold no record for —
    ///     the system evaluation stands in, and its verdict is what we report.
    private static func verifyPeer(secTrust: sec_trust_t?,
                                   expected: DeviceCertificate?,
                                   journal: PeerVerificationJournal,
                                   complete: @escaping sec_protocol_verify_complete_t) {
        guard let secTrust else {
            journal.record("the peer offered no certificate")
            complete(false)
            return
        }
        let trust = sec_trust_copy_ref(secTrust).takeRetainedValue()
        let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
        guard let leaf = chain.first else {
            journal.record("the peer chain was empty")
            complete(false)
            return
        }
        let presented = DeviceCertificate(der: SecCertificateCopyData(leaf) as Data)

        if let expected {
            if expected.matches(presented) {
                complete(true)
                return
            }
            journal.record(describeMismatch(expected: expected, presented: presented))
            complete(false)
            return
        }

        var error: CFError?
        if SecTrustEvaluateWithError(trust, &error) {
            complete(true)
            return
        }
        let reason = error.map { ($0 as Error).localizedDescription } ?? "trust evaluation failed"
        journal.record(reason)
        complete(false)
    }

    static func describeMismatch(expected: DeviceCertificate, presented: DeviceCertificate) -> String {
        TunnelError.peerCertificateMismatch(expected: expected.sha256Hex,
                                            actual: presented.sha256Hex).localizedDescription
    }
}

// MARK: - Verification journal

/// The verify block runs on its own queue with no way to hand a reason back to
/// the caller, so it writes into this and the dial reports it.
private final class PeerVerificationJournal {
    private let lock = NSLock()
    private var stored: String?

    func record(_ finding: String) {
        lock.lock()
        if stored == nil { stored = finding }
        lock.unlock()
    }

    var finding: String? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

// MARK: - Resolution gate

/// Guarantees a continuation is resumed exactly once when a network completion
/// and a deadline race. Same pattern as `LocalDevVPNTunnelProbe`, which solved
/// this for the reachability probe.
private final class TunnelResolutionGate {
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
