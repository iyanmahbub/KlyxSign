//
//  PairingService.swift
//  KlyxSign
//
//  The client half of pairing: the record we keep, and the lockdown cycles that
//  prove it against the device.
//
//  A pairing record is the only durable output of pairing. It names us to the
//  phone (`HostID`, `SystemBUID`, our certificate) and names the phone to us (its
//  certificate, which is what the tunnel pins). Everything else — tunnel address,
//  service port, session ID — lives for one exchange and is thrown away.
//
//  The record is read tolerantly and written strictly:
//
//    * Read: pairing files in the wild spell the same field as `HostCertificate`
//      (lockdown) or `host_certificate` (RemotePairing), and carry the host key
//      as raw bytes or base64. Every spelling is accepted, and fields this
//      transport does not understand are preserved so a record round-trips
//      without loss. Only a field we actually need may make us fail.
//    * Write: complete file protection, always. The record is unreadable while
//      the phone is locked, which is stricter than the first-unlock default and
//      is exactly what `PairingRecordStore.protectExistingRecord` re-asserts.
//
//  The private key never goes in the plist. It stays in the Keychain under the
//  fixed tag `PairingHostIdentity` owns, the same arrangement `LocalCA` uses for
//  the localhost leaf; the record carries the certificate that matches it.
//
//  The four lockdown cycles this file implements are `GetValue`, `StartSession`,
//  `Pair` and `ValidatePair`, plus `StartService`, which is how anything else —
//  AFC, the installation proxy — is reached.
//

import Foundation
import KlyxShared

// MARK: - Errors

enum PairingServiceError: LocalizedError, Equatable {
    case recordUnreadable(String)
    case recordMissingFields(String)
    case protocolFailure(String)
    case serviceUnavailable(String)
    case pairingRejected(String)
    case identityCreation(String)
    case listenerFailed(String)
    case cancelled
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .recordUnreadable(let reason):
            return "The pairing record could not be read or written: \(reason)"
        case .recordMissingFields(let fields):
            return "The pairing record is missing \(fields). Pair this iPhone again."
        case .protocolFailure(let reason):
            return "The device answered the pairing protocol unexpectedly: \(reason)"
        case .serviceUnavailable(let reason):
            return "The device did not start the requested service: \(reason)"
        case .pairingRejected(let reason):
            return "Pairing was refused: \(reason)"
        case .identityCreation(let reason):
            return "The pairing host identity could not be created: \(reason)"
        case .listenerFailed(let reason):
            return "The pairable host could not listen for the iPhone: \(reason)"
        case .cancelled:
            return "Pairing was cancelled."
        case .timedOut(let operation):
            return "Pairing timed out while \(operation)."
        }
    }
}

// MARK: - Pairing record

/// A pairing record: the plist on disk, plus typed access to the fields this
/// transport needs. Unknown fields are preserved verbatim.
struct PairingRecord {
    /// `Application Support/KlyxSign/rp_pairing_file.plist` — the same path the
    /// signer UI's `DeviceLink.pairingFile` resolves to, expressed through
    /// `KlyxShared` so the transport does not reach into the vendored tree.
    static var defaultURL: URL {
        KlyxPaths.support.appendingPathComponent("rp_pairing_file.plist")
    }

    /// Keys this transport reads, with every spelling seen in the wild.
    private enum Field {
        static let hostID = ["HostID", "host_id", "HostId"]
        static let systemBUID = ["SystemBUID", "system_buid", "SystemBuid"]
        static let identifier = ["identifier", "Identifier", "device_identifier"]
        static let deviceCertificate = ["DeviceCertificate", "device_certificate", "DeviceCert"]
        static let hostCertificate = ["HostCertificate", "host_certificate", "HostCert"]
        static let publicKey = ["public_key", "publicKey", "PublicKey"]
        static let services = ["services", "Services", "ServiceNames"]
    }

    private(set) var fields: [String: Any]

    init(fields: [String: Any]) {
        self.fields = fields
    }

    init(data: Data) throws {
        do {
            let plist = try PropertyListSerialization.propertyList(from: data,
                                                                   options: [],
                                                                   format: nil)
            guard let dictionary = plist as? [String: Any] else {
                throw PairingServiceError.recordUnreadable("the top level is not a dictionary")
            }
            self.fields = dictionary
        } catch let error as PairingServiceError {
            throw error
        } catch {
            throw PairingServiceError.recordUnreadable(error.localizedDescription)
        }
    }

    static func load(from url: URL) throws -> PairingRecord {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw PairingServiceError.recordUnreadable("\(url.lastPathComponent) does not exist")
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PairingServiceError.recordUnreadable(error.localizedDescription)
        }
        return try PairingRecord(data: data)
    }

    /// Serialises the record. Callers decide the destination; the protection class
    /// is not optional and is applied by `write(to:)`.
    func serialized() throws -> Data {
        do {
            return try PropertyListSerialization.data(fromPropertyList: fields,
                                                      format: .xml,
                                                      options: 0)
        } catch {
            throw PairingServiceError.recordUnreadable(error.localizedDescription)
        }
    }

    /// Persists with complete file protection.
    func write(to url: URL) throws {
        let data = try serialized()
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory,
                                                 withIntermediateDirectories: true)
        do {
            try data.write(to: url, options: .completeFileProtection)
        } catch {
            throw PairingServiceError.recordUnreadable(error.localizedDescription)
        }
    }

    // MARK: Typed access

    var hostID: String? { string(Field.hostID) }
    var systemBUID: String? { string(Field.systemBUID) }
    var identifier: String? { string(Field.identifier) }

    var deviceCertificate: DeviceCertificate? {
        data(Field.deviceCertificate).map(DeviceCertificate.init(der:))
    }

    var hostCertificate: DeviceCertificate? {
        data(Field.hostCertificate).map(DeviceCertificate.init(der:))
    }

    var publicKey: Data? { data(Field.publicKey) }

    /// Service names the record lists, when it lists any.
    var services: [String] {
        guard let raw = anyKey(Field.services) else { return [] }
        if let names = raw as? [String] { return names }
        if let dictionary = raw as? [String: Any] { return dictionary.keys.sorted() }
        return []
    }

    /// The identity we present in a TLS handshake. Requires the Keychain to still
    /// hold the private key matching the stored certificate.
    var hostIdentity: TunnelTLSIdentity? {
        guard let certificate = hostCertificate,
              let key = PairingHostIdentity.existingKey() else { return nil }
        return TunnelTLSIdentity(certificateDER: certificate.der, privateKey: key)
    }

    /// True when the record carries enough to open a session without pairing again.
    var isUsable: Bool {
        deviceCertificate != nil && !(hostID ?? "").isEmpty
    }

    // MARK: Internals

    private func anyKey(_ candidates: [String]) -> Any? {
        for key in candidates {
            if let value = fields[key] { return value }
            if let match = fields.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                return fields[match]
            }
        }
        return nil
    }

    private func string(_ candidates: [String]) -> String? {
        guard let raw = anyKey(candidates) else { return nil }
        if let text = raw as? String { return text }
        if let number = raw as? NSNumber { return number.stringValue }
        if let data = raw as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

    private func data(_ candidates: [String]) -> Data? {
        guard let raw = anyKey(candidates) else { return nil }
        if let data = raw as? Data { return data }
        if let text = raw as? String {
            // Records written by other tools sometimes base64-encode the blob.
            if let decoded = Data(base64Encoded: text, options: [.ignoreUnknownCharacters]) {
                return decoded
            }
            return Data(text.utf8)
        }
        return nil
    }
}

// MARK: - Service handle

/// One service the device started for us: the port it assigned, and whether that
/// port expects TLS.
struct PairingServiceHandle {
    let service: String
    let port: UInt16
    let endpoint: TunnelEndpoint
    let enableServiceSSL: Bool

    var description: String { "\(service) on port \(port)" }
}

// MARK: - Client role

/// Speaks lockdown to the device through the tunnel.
///
/// One instance per operation: the C bridge creates one for each call, so the
/// mutable session state below never has to be made concurrent.
final class PairingService {
    let endpoint: TunnelEndpoint
    let recordURL: URL
    let label: String

    private(set) var sessionID: String?
    private var link: TunnelConnection?

    /// How long a single lockdown round trip may take.
    static let requestTimeout: TimeInterval = 8

    /// How long a dial plus handshake may take.
    static let handshakeTimeout: TimeInterval = 20

    init(endpoint: TunnelEndpoint = .localDevVPN,
         recordURL: URL = PairingRecord.defaultURL,
         label: String = "KlyxSign") {
        self.endpoint = endpoint
        self.recordURL = recordURL
        self.label = label
    }

    // MARK: Record

    func loadRecord() throws -> PairingRecord {
        try PairingRecord.load(from: recordURL)
    }

    // MARK: Session

    /// Opens the tunnel endpoint and starts a lockdown session with the stored
    /// pairing record. Returns the session ID the device assigned, or an empty
    /// string for an unauthenticated session.
    @discardableResult
    func openSession(record: PairingRecord?) async throws -> String {
        link = try await dial(record: record)

        let greeting = try await send(LockdownRequest.queryType(label: label))
        if let type = greeting.type, type != LockdownService.lockdown {
            throw PairingServiceError.protocolFailure("expected \(LockdownService.lockdown), got \(type)")
        }
        if greeting.failed {
            throw PairingServiceError.protocolFailure(greeting.failureDescription)
        }

        guard let record, record.isUsable else { return "" }
        return try await startSession(record: record)
    }

    /// `StartSession`: presents the pairing record's host identity and receives
    /// the session the rest of the exchange is tagged with.
    @discardableResult
    func startSession(record: PairingRecord) async throws -> String {
        guard let hostID = record.hostID else {
            throw PairingServiceError.recordMissingFields("HostID")
        }
        let reply = try await send(LockdownRequest.startSession(label: label,
                                                                hostID: hostID,
                                                                systemBUID: record.systemBUID ?? hostID))
        if reply.failed {
            throw PairingServiceError.pairingRejected(reply.failureDescription)
        }
        guard let sessionID = reply.sessionID else {
            throw PairingServiceError.protocolFailure("StartSession returned no SessionID")
        }
        self.sessionID = sessionID
        return sessionID
    }

    func stopSession() async {
        guard let link, let sessionID else { return }
        _ = try? await send(LockdownRequest.stopSession(label: label, sessionID: sessionID))
        self.sessionID = nil
        link.cancel()
        self.link = nil
    }

    /// Drops the connection without a `StopSession` round trip. For error paths,
    /// where a polite goodbye would only add a second failure to report.
    func cancel() {
        link?.cancel()
        link = nil
        sessionID = nil
    }

    // MARK: Value queries

    /// `GetValue`: one key from the device, or the whole value dictionary when
    /// `key` is nil.
    func getValue(_ key: String?) async throws -> Any? {
        let reply = try await send(LockdownRequest.getValue(label: label,
                                                            sessionID: sessionID,
                                                            key: key))
        if reply.failed {
            throw PairingServiceError.protocolFailure(reply.failureDescription)
        }
        return reply.value
    }

    // MARK: Pairing cycles

    /// `ValidatePair`: asks the device whether the stored record is still good.
    /// Returns false rather than throwing when the device simply says no, so a
    /// caller can tell "needs pairing" from "the tunnel broke".
    func validatePairing(record: PairingRecord) async throws -> Bool {
        let reply = try await send(LockdownRequest.validatePair(label: label,
                                                                sessionID: sessionID,
                                                                record: record.fields))
        if let error = reply.error { return error == "ValidPair" }
        return true
    }

    /// `Pair`: the device-initiated pairing challenge. Lockdown answers
    /// `PairingDialogResponsePending` while the user is still looking at the
    /// prompt, so this polls until the device decides, the deadline passes, or the
    /// caller cancels.
    func pair(record: PairingRecord,
              isCancelled: @escaping () -> Bool = { false },
              timeout: TimeInterval = 60) async throws -> PairingRecord {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if isCancelled() { throw PairingServiceError.cancelled }
            guard Date() < deadline else {
                throw PairingServiceError.timedOut("waiting for the pairing dialog")
            }
            let reply = try await send(LockdownRequest.pair(label: label,
                                                            sessionID: sessionID,
                                                            record: record.fields))
            guard let error = reply.error else { return record }
            switch error {
            case "ValidPair":
                return record
            case "PairingDialogResponsePending", "RequestPairingDialogPending":
                try await Task.sleep(nanoseconds: 500_000_000)
            default:
                throw PairingServiceError.pairingRejected(reply.failureDescription)
            }
        }
    }

    // MARK: Services

    /// `StartService` for one named service.
    func startService(_ service: String) async throws -> PairingServiceHandle {
        let reply = try await send(LockdownRequest.startService(label: label,
                                                                sessionID: sessionID,
                                                                service: service))
        if reply.failed {
            throw PairingServiceError.serviceUnavailable(reply.failureDescription)
        }
        guard let port = reply.port, port > 0 else {
            throw PairingServiceError.protocolFailure("\(service) returned no port")
        }
        return PairingServiceHandle(service: service,
                                    port: port,
                                    endpoint: endpoint.service(port),
                                    enableServiceSSL: reply.enableServiceSSL)
    }

    /// Opens a data connection to a service the device started for us, applying
    /// TLS when the device asked for it.
    func openServiceConnection(_ handle: PairingServiceHandle,
                               record: PairingRecord?) async throws -> TunnelConnection {
        let connection = TunnelConnection(endpoint: handle.endpoint)
        if handle.enableServiceSSL {
            try await connection.connect(tls: tlsConfiguration(for: record),
                                         timeout: Self.handshakeTimeout)
        } else {
            try await connection.connect(timeout: Self.handshakeTimeout)
        }
        return connection
    }

    /// The services the device lists.
    ///
    /// `ListServices` is asked first. When the endpoint does not implement it we
    /// fall back to starting each service in the install pipeline and reporting
    /// the ones that answered — slower, but still an honest distinction between
    /// "reachable" and "usable".
    func discoverServices() async throws -> [String] {
        guard link != nil else {
            throw PairingServiceError.protocolFailure("there is no open lockdown session")
        }
        if let listed = try? await send(LockdownRequest.listServices(label: label, sessionID: sessionID)),
           !listed.failed {
            let names = listed.serviceNames
            if !names.isEmpty { return names }
        }

        var started: [String] = []
        for service in LockdownService.installPipeline {
            guard let handle = try? await startService(service) else { continue }
            started.append(handle.service)
        }
        guard !started.isEmpty else {
            throw PairingServiceError.serviceUnavailable(
                "the device listed no services and started none of \(LockdownService.installPipeline.joined(separator: ", "))"
            )
        }
        return started
    }

    // MARK: Internals

    /// Dials the pairing endpoint. TLS goes first — peer pinned to the stored
    /// certificate, our host identity presented — and a plaintext dial is the
    /// fallback for endpoints that answer in the clear. With a stored peer
    /// certificate a TLS failure is fatal: silently downgrading would defeat the
    /// pin, which is the entire point of storing the certificate.
    private func dial(record: PairingRecord?) async throws -> TunnelConnection {
        let connection = TunnelConnection(endpoint: endpoint)
        do {
            try await connection.connect(tls: tlsConfiguration(for: record),
                                         timeout: Self.handshakeTimeout)
            return connection
        } catch {
            connection.cancel()
            guard record?.deviceCertificate == nil else { throw error }
        }
        let plaintext = TunnelConnection(endpoint: endpoint)
        try await plaintext.connect(timeout: Self.handshakeTimeout)
        return plaintext
    }

    private func tlsConfiguration(for record: PairingRecord?) -> TunnelTLSConfiguration? {
        guard let record else { return nil }
        return TunnelTLSConfiguration(localIdentity: record.hostIdentity,
                                      expectedPeer: record.deviceCertificate,
                                      serverName: nil)
    }

    private func send(_ request: [String: Any]) async throws -> LockdownMessage {
        guard let link else {
            throw PairingServiceError.protocolFailure("there is no open lockdown session")
        }
        try await link.sendFramed(request, timeout: Self.requestTimeout)
        return try await link.receiveFramed(timeout: Self.requestTimeout)
    }
}
