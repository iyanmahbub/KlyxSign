//
//  PairingHostServer.swift
//  KlyxSign
//
//  The host half of pairing: being the thing an iPhone pairs *with*.
//
//  Pairing is not something we do to the phone. On iOS 27 the phone discovers a
//  pairable host over Bonjour, the user taps it in Settings → Developer Mode, and
//  the phone dials us. So for that one exchange this process is a server:
//
//    1. Listen on an ephemeral TLS port, presenting a certificate we minted.
//    2. Hand the port and a Bonjour payload back to the caller, which advertises
//       `_remotepairing-pairable-host._tcp` (that is `PairingHost` in the signer
//       UI; the transport stays out of service discovery).
//    3. Accept the phone, read its `Pair` request, and generate a six-digit code
//       the caller shows. The user types that code on the iPhone — the code never
//       crosses the wire, which is what makes it a pairing code and not a secret.
//    4. Wait for the phone to confirm, answer `ValidatePair`, and write the record
//       the client role will use from then on.
//
//  Cancellation is cooperative and polled, because the caller signals it from
//  another thread through a token we do not own. Every wait in this file is
//  therefore a bounded loop rather than an open-ended continuation.
//
//  The host identity (RSA key + self-signed certificate) is minted here rather
//  than in the pairing service: it belongs to the role that has to *present* it,
//  and the client role only ever reads it back out of the Keychain.
//

import Foundation
import KlyxShared
import Network
import Security

// MARK: - Host identity

/// Mints and reuses the RSA key and self-signed certificate this device presents
/// when an iPhone pairs with it.
///
/// The key is permanent in the Keychain under one fixed tag, so a later launch can
/// rebuild the same identity from a record that only stores the certificate. The
/// certificate is assembled with the C core's `sayo_x509_*` helpers and signed with
/// `SecKeyCreateSignature`, exactly the way `LocalCA` builds the localhost leaf:
/// no hand-rolled DER in this file.
enum PairingHostIdentity {
    static let keyTag = "com.klyxsign.app.pairinghost".data(using: .utf8)

    static func existingKey() -> SecKey? {
        guard let keyTag else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: keyTag,
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecReturnRef as String: true
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let value = result else { return nil }
        return value as? SecKey
    }

    static func makeKey() throws -> SecKey {
        guard let keyTag else {
            throw PairingServiceError.identityCreation("the key tag is not valid UTF-8")
        }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,
                kSecAttrApplicationTag as String: keyTag,
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            ]
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "unknown error"
            throw PairingServiceError.identityCreation(reason)
        }
        return key
    }

    /// Returns the stored key, creating it once if this is the first pairing.
    static func key() throws -> SecKey {
        if let existing = existingKey() { return existing }
        return try makeKey()
    }

    /// Builds (or rebuilds) the self-signed host certificate for `commonName`.
    static func make(commonName: String, days: Int = 825) throws -> TunnelTLSIdentity {
        let privateKey = try key()
        guard let publicKey = SecKeyCopyPublicKey(privateKey),
              let publicDER = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              !publicDER.isEmpty else {
            throw PairingServiceError.identityCreation("cannot export the host public key")
        }

        let now = Int64(Date().timeIntervalSince1970)
        var tbs = sayo_buf()
        let status = publicDER.withUnsafeBytes { bytes in
            sayo_x509_tbs(UInt64(now), commonName, commonName, "KlyxSign",
                          now - 3600, now + Int64(max(1, days)) * 86400,
                          bytes.bindMemory(to: UInt8.self).baseAddress, publicDER.count,
                          bytes.bindMemory(to: UInt8.self).baseAddress, publicDER.count,
                          0, nil, nil, &tbs)
        }
        guard status == 0, let tbsPointer = tbs.data else {
            sayo_buf_free(&tbs)
            throw PairingServiceError.identityCreation("sayo_x509_tbs failed")
        }
        let tbsData = Data(bytes: tbsPointer, count: tbs.len)
        sayo_buf_free(&tbs)

        guard let signature = SecKeyCreateSignature(privateKey,
                                                    .rsaSignatureMessagePKCS1v15SHA256,
                                                    tbsData as CFData,
                                                    nil) as Data?,
              !signature.isEmpty else {
            throw PairingServiceError.identityCreation("cannot sign the host certificate")
        }

        var certificate = sayo_buf()
        let finished = tbsData.withUnsafeBytes { tbsBytes in
            signature.withUnsafeBytes { signatureBytes in
                sayo_x509_finish(tbsBytes.bindMemory(to: UInt8.self).baseAddress, tbsData.count,
                                 signatureBytes.bindMemory(to: UInt8.self).baseAddress, signature.count,
                                 &certificate)
            }
        }
        defer { sayo_buf_free(&certificate) }
        guard finished == 0, let certificatePointer = certificate.data else {
            throw PairingServiceError.identityCreation("sayo_x509_finish failed")
        }
        let der = Data(bytes: certificatePointer, count: certificate.len)

        guard let identity = TunnelTLSIdentity(certificateDER: der, privateKey: privateKey) else {
            throw PairingServiceError.identityCreation("the generated certificate is not a certificate")
        }
        return identity
    }
}

// MARK: - Host role

/// Runs one pairing exchange as the pairable host.
final class PairingHostServer {

    /// How long the listener may take to come up. It is local, so this only ever
    /// fires when the radio or the VPN is in a bad state.
    static let listenTimeout: TimeInterval = 10

    /// How long the user has to reach Settings, tap the host and type the code.
    static let pairingTimeout: TimeInterval = 180

    /// One poll interval while waiting for the phone. Short enough that
    /// cancellation feels immediate, long enough not to spin.
    static let pollInterval: TimeInterval = 0.25

    /// Request names and status words this side of the exchange uses.
    /// (Named `Handshake`, not `Protocol`: that name is a Swift typealias for
    /// Objective-C protocols and shadowing it inside a type is a trap.)
    private enum Handshake {
        static let pair = "Pair"
        static let validatePair = "ValidatePair"
        static let pinRequired = "PINRequired"
        static let validPair = "ValidPair"
    }

    private let name: String
    private let outputURL: URL
    private let queue = DispatchQueue(label: "com.klyxsign.devicetransport.pairing-host")

    private let lock = NSLock()
    private var listener: NWListener?
    private var pending: [NWConnection] = []
    private var active: TunnelConnection?
    private var stopped = false

    private let hostID = UUID().uuidString
    private let systemBUID = UUID().uuidString

    init(name: String, outputURL: URL) {
        self.name = name
        self.outputURL = outputURL
    }

    // MARK: Entry point

    /// Runs pairing to completion.
    ///
    /// `ready` is called once the listening port is known — before the phone has
    /// connected — because advertising is what tells the phone where to connect.
    /// `pin` is called when a code has been generated. Both are plain closures
    /// because the C bridge has to marshal them back across the ABI boundary
    /// itself.
    func run(ready: @escaping (UInt16, String) -> Void,
             pin: @escaping (String) -> Void,
             isCancelled: @escaping () -> Bool) async throws {
        let identity = try PairingHostIdentity.make(commonName: name)
        let listener = try makeListener(identity: identity)
        store(listener: listener)
        listener.newConnectionHandler = { [weak self] connection in
            self?.accept(connection)
        }
        listener.start(queue: queue)

        let port = try await awaitListeningPort(listener, isCancelled: isCancelled)
        ready(port, Self.advertisementJSON(name: name))

        let accepted = try await awaitPhone(isCancelled: isCancelled)
        let link = TunnelConnection(adopting: accepted,
                                    endpoint: TunnelEndpoint(host: Klyx.pairingTunnelAddress, port: port),
                                    queue: queue)
        store(active: link)

        let record = try await handshake(link: link, identity: identity, pin: pin, isCancelled: isCancelled)
        try record.write(to: outputURL)
        try? await Task.sleep(nanoseconds: 100_000_000)
        shutdown()
    }

    /// Stops listening and drops any connection in flight. Safe to call more than
    /// once, and safe to call while `run` is between two polls.
    func stop() {
        lock.lock()
        stopped = true
        let listener = self.listener
        let active = self.active
        let pending = self.pending
        self.listener = nil
        self.active = nil
        self.pending = []
        lock.unlock()

        listener?.cancel()
        active?.cancel()
        pending.forEach { $0.cancel() }
    }

    // MARK: Listener

    private func makeListener(identity: TunnelTLSIdentity) throws -> NWListener {
        let tls = NWProtocolTLS.Options()
        guard let secIdentity = identity.secIdentity else {
            throw PairingServiceError.identityCreation("the certificate and key do not form a usable identity")
        }
        sec_protocol_options_set_local_identity(tls.securityProtocolOptions, secIdentity)
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions,
                                                          TunnelTLSConfiguration.minimumTLSVersion)

        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30

        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.allowLocalEndpointReuse = true
        do {
            return try NWListener(using: parameters, on: .any)
        } catch {
            throw PairingServiceError.listenerFailed(error.localizedDescription)
        }
    }

    private func awaitListeningPort(_ listener: NWListener,
                                    isCancelled: @escaping () -> Bool) async throws -> UInt16 {
        let deadline = Date().addingTimeInterval(Self.listenTimeout)
        while Date() < deadline {
            if isCancelled() { throw PairingServiceError.cancelled }
            if let port = listener.port, listener.state == .ready { return port.rawValue }
            if case .failed(let error) = listener.state {
                throw PairingServiceError.listenerFailed(error.localizedDescription)
            }
            try await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
        }
        throw PairingServiceError.listenerFailed("the listener never became ready")
    }

    private func accept(_ connection: NWConnection) {
        lock.lock()
        guard !stopped, pending.isEmpty else {
            // One phone at a time: a second dialler is told nothing and dropped.
            lock.unlock()
            connection.cancel()
            return
        }
        pending.append(connection)
        lock.unlock()
        connection.start(queue: queue)
    }

    private func awaitPhone(isCancelled: @escaping () -> Bool) async throws -> NWConnection {
        let deadline = Date().addingTimeInterval(Self.pairingTimeout)
        while Date() < deadline {
            if isCancelled() { throw PairingServiceError.cancelled }
            lock.lock()
            let accepted = pending.first
            if accepted != nil { pending.removeAll() }
            lock.unlock()
            if let accepted { return accepted }
            try await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
        }
        throw PairingServiceError.timedOut("waiting for the iPhone to connect")
    }

    // MARK: Handshake

    /// The exchange itself: read the phone's `Pair` request, show a code, wait for
    /// the phone to confirm it, and return the record to persist.
    private func handshake(link: TunnelConnection,
                           identity: TunnelTLSIdentity,
                           pin: @escaping (String) -> Void,
                           isCancelled: @escaping () -> Bool) async throws -> PairingRecord {
        let opening = try await link.receiveFramed(timeout: Self.handshakeTimeout)
        guard opening.request == Handshake.pair else {
            let seen = opening.request ?? "nothing"
            throw PairingServiceError.protocolFailure("expected a \(Handshake.pair) request, received \(seen)")
        }
        if opening.failed {
            throw PairingServiceError.pairingRejected(opening.failureDescription)
        }
        guard let deviceFields = opening.dictionary(forKey: LockdownKey.pairRecord) else {
            throw PairingServiceError.recordMissingFields(LockdownKey.pairRecord)
        }
        let device = PairingRecord(fields: deviceFields)
        guard let deviceCertificate = device.deviceCertificate else {
            throw PairingServiceError.recordMissingFields("the device certificate")
        }

        let code = try Self.generatePairingCode()
        pin(code)

        var reply: [String: Any] = [LockdownKey.request: Handshake.pair,
                                    LockdownKey.status: Handshake.pinRequired]
        reply[LockdownKey.pairRecord] = Self.hostFields(hostID: hostID,
                                                        systemBUID: systemBUID,
                                                        identity: identity)
        try await link.sendFramed(reply, timeout: Self.messageTimeout)

        _ = try await awaitConfirmation(link: link, isCancelled: isCancelled)

        var fields = deviceFields
        fields.merge(Self.hostFields(hostID: hostID,
                                     systemBUID: systemBUID,
                                     identity: identity)) { _, ours in ours }
        fields["DeviceCertificate"] = deviceCertificate.der
        fields["HostID"] = hostID
        fields["SystemBUID"] = systemBUID
        return PairingRecord(fields: fields)
    }

    /// Waits for the phone to accept the code.
    ///
    /// Either shape is accepted, because both are in use: the phone may send
    /// `ValidatePair` (asking us to confirm the record) or a plain `Pair` reply
    /// carrying the result. Reads use a one-second timeout so cancellation and the
    /// overall deadline stay responsive.
    private func awaitConfirmation(link: TunnelConnection,
                                   isCancelled: @escaping () -> Bool) async throws -> LockdownMessage {
        let deadline = Date().addingTimeInterval(Self.pairingTimeout)
        while true {
            if isCancelled() { throw PairingServiceError.cancelled }
            guard Date() < deadline else {
                throw PairingServiceError.timedOut("waiting for pairing to be confirmed on the iPhone")
            }
            let message: LockdownMessage
            do {
                message = try await link.receiveFramed(timeout: 1)
            } catch TunnelError.timedOut {
                continue
            }
            switch message.request {
            case Handshake.validatePair:
                try await link.sendFramed([LockdownKey.request: Handshake.validatePair,
                                           LockdownKey.error: Handshake.validPair],
                                          timeout: Self.messageTimeout)
                return message
            case Handshake.pair:
                if message.failed {
                    throw PairingServiceError.pairingRejected(message.failureDescription)
                }
                return message
            default:
                continue
            }
        }
    }

    /// Six digits, from the system CSPRNG, uniform over 000000…999999.
    static func generatePairingCode() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw PairingServiceError.protocolFailure("the system random generator is unavailable")
        }
        let value = bytes.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) } % 1_000_000
        return String(format: "%06u", value)
    }

    /// The Bonjour payload the caller advertises:
    /// `{"name": instance, "txt": {k: v}}`, exactly as `sayoidev.h` documents.
    static func advertisementJSON(name: String) -> String {
        let payload: [String: Any] = [
            "name": name,
            "txt": ["instance": name, "pairing": "1", "transport": "tcp"]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    private static func hostFields(hostID: String,
                                   systemBUID: String,
                                   identity: TunnelTLSIdentity) -> [String: Any] {
        [ "HostID": hostID,
          "SystemBUID": systemBUID,
          "HostCertificate": identity.certificateDER ]
    }

    // MARK: Timeouts

    private static let handshakeTimeout: TimeInterval = 30
    private static let messageTimeout: TimeInterval = 8

    // MARK: State

    private func store(listener: NWListener) {
        lock.lock()
        self.listener = listener
        lock.unlock()
    }

    private func store(active: TunnelConnection) {
        lock.lock()
        self.active = active
        lock.unlock()
    }

    private func shutdown() {
        stop()
    }
}
