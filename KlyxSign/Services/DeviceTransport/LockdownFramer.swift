//
//  LockdownFramer.swift
//  KlyxSign
//
//  Wire framing for Apple's lockdown protocol as it is spoken through the
//  LocalDevVPN pairing tunnel.
//
//  Every lockdown message is a 4-byte big-endian length followed by exactly that
//  many bytes of a UTF-8 XML property list:
//
//      +----------------+--------------------------------------+
//      | UInt32 (BE)    | PropertyListSerialization (XML)     |
//      | payload length | dictionary payload                  |
//      +----------------+--------------------------------------+
//
//  This file owns three things and nothing else:
//
//    1. The length prefix, in both directions, with a hard 16 MiB ceiling. The
//       ceiling is a guard, not a guess: a tunnel peer that announces a 4 GiB
//       frame would otherwise be allocation-faithful and we would happily try.
//    2. Property-list (de)serialisation, so no other file in the transport has to
//       touch `PropertyListSerialization` directly.
//    3. The typed vocabulary of the protocol: the keys lockdown uses, the requests
//       this transport sends, the error strings it answers with, and the service
//       identifiers it can start.
//
//  The dictionary boundary is deliberately the *only* untyped surface. Callers
//  build requests through `LockdownRequest` and read replies through
//  `LockdownMessage`, so a typo in a key name is a compile error rather than a
//  protocol error that only shows up against real hardware.
//

import Foundation

// MARK: - Errors

enum LockdownFramingError: LocalizedError, Equatable {
    case emptyPayload
    case payloadTooLarge(Int)
    case truncatedPrefix
    case invalidLength(Int)
    case undecodablePayload(String)

    var errorDescription: String? {
        switch self {
        case .emptyPayload:
            return "Lockdown refused to serialise an empty message."
        case .payloadTooLarge(let bytes):
            return "Lockdown message is \(bytes) bytes, above the "
                + "\(LockdownFramer.maximumFrameSize) byte frame guard."
        case .truncatedPrefix:
            return "The lockdown length prefix arrived incomplete."
        case .invalidLength(let length):
            return "The peer announced an invalid lockdown frame length (\(length))."
        case .undecodablePayload(let reason):
            return "The peer sent a lockdown message that is not a property list: \(reason)"
        }
    }
}

// MARK: - Framing

enum LockdownFramer {

    /// Apple prefixes every lockdown message with its payload length as an
    /// unsigned 32-bit big-endian integer.
    static let lengthPrefixSize = 4

    /// Nothing legitimate in this protocol comes close to this. A peer that
    /// announces more is either corrupt or hostile, and either way we refuse to
    /// allocate for it instead of dying on a bad malloc.
    static let maximumFrameSize = 16 * 1024 * 1024

    /// Serialises a lockdown dictionary into a ready-to-send frame:
    /// length prefix plus XML plist payload.
    static func encode(_ message: [String: Any]) throws -> Data {
        try frame(payload: payload(for: message))
    }

    /// XML property-list bytes for a message, without the length prefix.
    static func payload(for message: [String: Any]) throws -> Data {
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: message,
                                                          format: .xml,
                                                          options: 0)
            guard !data.isEmpty else { throw LockdownFramingError.emptyPayload }
            return data
        } catch let error as LockdownFramingError {
            throw error
        } catch {
            throw LockdownFramingError.undecodablePayload(error.localizedDescription)
        }
    }

    /// Wraps an already-serialised payload in its length prefix.
    static func frame(payload: Data) throws -> Data {
        try validate(payloadLength: payload.count)
        var frame = Data(capacity: lengthPrefixSize + payload.count)
        var length = UInt32(payload.count).bigEndian
        withUnsafeBytes(of: &length) { frame.append(contentsOf: $0) }
        frame.append(payload)
        return frame
    }

    static func validate(payloadLength: Int) throws {
        guard payloadLength > 0 else { throw LockdownFramingError.emptyPayload }
        guard payloadLength <= maximumFrameSize else {
            throw LockdownFramingError.payloadTooLarge(payloadLength)
        }
    }

    /// Reads the announced payload length out of a 4-byte prefix.
    static func payloadLength(fromPrefix prefix: Data) throws -> Int {
        guard prefix.count == lengthPrefixSize else { throw LockdownFramingError.truncatedPrefix }
        let bytes = [UInt8](prefix)
        let announced = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
        guard announced > 0, announced <= UInt32(maximumFrameSize) else {
            throw LockdownFramingError.invalidLength(Int(announced))
        }
        return Int(announced)
    }

    /// Parses a complete payload back into a dictionary.
    static func decodeMessage(from payload: Data) throws -> [String: Any] {
        do {
            let plist = try PropertyListSerialization.propertyList(from: payload,
                                                                   options: [],
                                                                   format: nil)
            guard let dictionary = plist as? [String: Any] else {
                throw LockdownFramingError.undecodablePayload("top level is not a dictionary")
            }
            return dictionary
        } catch let error as LockdownFramingError {
            throw error
        } catch {
            throw LockdownFramingError.undecodablePayload(error.localizedDescription)
        }
    }
}

// MARK: - Protocol vocabulary

/// Keys lockdown uses. Named once, so a request built here and a reply parsed
/// here cannot disagree about spelling.
enum LockdownKey {
    static let label = "Label"
    static let request = "Request"
    static let error = "Error"
    static let errorDescription = "ErrorDescription"
    static let value = "Value"
    static let key = "Key"
    static let domain = "Domain"
    static let type = "Type"
    static let sessionID = "SessionID"
    static let hostID = "HostID"
    static let systemBUID = "SystemBUID"
    static let enableSessionSSL = "EnableSessionSSL"
    static let pairRecord = "PairRecord"
    static let service = "Service"
    static let port = "Port"
    static let enableServiceSSL = "EnableServiceSSL"
    static let services = "Services"
    static let status = "Status"
    static let command = "Command"
    static let percent = "Percent"
    static let message = "Message"
}

/// Service identifiers this transport starts on the device. These are the
/// documented lockdown service names; the tunnel merely relays them.
enum LockdownService {
    static let lockdown = "com.apple.mobile.lockdown"
    static let afc = "com.apple.afc"
    static let installationProxy = "com.apple.mobile.installation_proxy"

    /// The port lockdown listens on inside the device, reached through the
    /// tunnel proxy's CONNECT.
    static let lockdownPort: UInt16 = 62078

    /// Every service `sayo_idev_check` reports and `sayo_idev_install` uses.
    static let installPipeline: [String] = [lockdown, afc, installationProxy]
}

/// The requests this transport sends, as typed constructors over the dictionary
/// vocabulary. Keeping them here means the pairing service and the installer
/// cannot drift into hand-rolled dictionaries with mistyped keys.
enum LockdownRequest {

    static func queryType(label: String) -> [String: Any] {
        [LockdownKey.label: label, LockdownKey.request: "QueryType"]
    }

    static func getValue(label: String,
                         sessionID: String?,
                         key: String? = nil,
                         domain: String? = nil) -> [String: Any] {
        var message = base(label: label, request: "GetValue", sessionID: sessionID)
        if let key { message[LockdownKey.key] = key }
        if let domain { message[LockdownKey.domain] = domain }
        return message
    }

    static func startSession(label: String,
                             hostID: String,
                             systemBUID: String) -> [String: Any] {
        var message = base(label: label, request: "StartSession", sessionID: nil)
        message[LockdownKey.hostID] = hostID
        message[LockdownKey.systemBUID] = systemBUID
        return message
    }

    static func stopSession(label: String, sessionID: String) -> [String: Any] {
        base(label: label, request: "StopSession", sessionID: sessionID)
    }

    static func validatePair(label: String,
                             sessionID: String?,
                             record: [String: Any]) -> [String: Any] {
        var message = base(label: label, request: "ValidatePair", sessionID: sessionID)
        message[LockdownKey.pairRecord] = record
        return message
    }

    static func pair(label: String,
                     sessionID: String?,
                     record: [String: Any]) -> [String: Any] {
        var message = base(label: label, request: "Pair", sessionID: sessionID)
        message[LockdownKey.pairRecord] = record
        return message
    }

    static func startService(label: String,
                             sessionID: String?,
                             service: String) -> [String: Any] {
        var message = base(label: label, request: "StartService", sessionID: sessionID)
        message[LockdownKey.service] = service
        return message
    }

    static func listServices(label: String, sessionID: String?) -> [String: Any] {
        base(label: label, request: "ListServices", sessionID: sessionID)
    }

    private static func base(label: String, request: String, sessionID: String?) -> [String: Any] {
        var message: [String: Any] = [LockdownKey.label: label, LockdownKey.request: request]
        if let sessionID, !sessionID.isEmpty { message[LockdownKey.sessionID] = sessionID }
        return message
    }
}

/// A parsed lockdown reply. Accessors are typed and nil-tolerant: a reply that
/// omits a field yields nil rather than a crash, because the peer is a device
/// we do not control.
struct LockdownMessage {
    let fields: [String: Any]

    init(fields: [String: Any]) {
        self.fields = fields
    }

    init(payload: Data) throws {
        self.fields = try LockdownFramer.decodeMessage(from: payload)
    }

    var request: String? { fields[LockdownKey.request] as? String }
    var error: String? { fields[LockdownKey.error] as? String }
    var errorDetail: String? { fields[LockdownKey.errorDescription] as? String }
    var sessionID: String? { fields[LockdownKey.sessionID] as? String }
    var type: String? { fields[LockdownKey.type] as? String }
    var status: String? { fields[LockdownKey.status] as? String }
    var command: String? { fields[LockdownKey.command] as? String }
    var value: Any? { fields[LockdownKey.value] }

    /// `EnableSessionSSL` / `EnableServiceSSL`: the device asks for TLS on the
    /// service port. Defaults to false when absent, which is what the tunnel
    /// plaintext path expects.
    var enableServiceSSL: Bool {
        (fields[LockdownKey.enableServiceSSL] as? Bool)
            ?? (fields[LockdownKey.enableSessionSSL] as? Bool)
            ?? false
    }

    var port: UInt16? {
        if let number = fields[LockdownKey.port] as? NSNumber { return number.uint16Value }
        if let text = fields[LockdownKey.port] as? String { return UInt16(text) }
        return nil
    }

    var percent: Int? {
        if let number = fields[LockdownKey.percent] as? NSNumber { return number.intValue }
        return nil
    }

    var stringValue: String? { value as? String }
    var dictionaryValue: [String: Any]? { value as? [String: Any] }

    /// One nested dictionary field, e.g. the `PairRecord` of a pairing request.
    func dictionary(forKey key: String) -> [String: Any]? {
        fields[key] as? [String: Any]
    }

    var serviceNames: [String] {
        guard let services = fields[LockdownKey.services] else { return [] }
        if let names = services as? [String] { return names }
        if let entries = services as? [[String: Any]] {
            return entries.compactMap { ($0[LockdownKey.service] as? String) ?? ($0["Name"] as? String) }
        }
        if let dictionary = services as? [String: Any] { return dictionary.keys.sorted() }
        return []
    }

    /// True when the device answered with an explicit error.
    var failed: Bool {
        guard let error, !error.isEmpty else { return false }
        return error != "ValidPair"
    }

    /// Human-readable failure text for diagnostics and the C error buffer.
    var failureDescription: String {
        guard let error, !error.isEmpty else { return "lockdown returned an unspecified error" }
        if let detail = errorDetail, !detail.isEmpty { return "\(error): \(detail)" }
        return LockdownErrorCode.describe(error)
    }

    /// Decodes the raw property list payload of a reply.
    static func decode(_ payload: Data) throws -> LockdownMessage {
        try LockdownMessage(payload: payload)
    }

    static func encode(_ message: [String: Any]) throws -> Data {
        try LockdownFramer.encode(message)
    }
}

// MARK: - Framed I/O

/// Reads and writes whole lockdown messages over a tunnel connection, so no
/// caller has to remember that the length prefix is separate from the payload.
extension TunnelConnection {

    /// Serialises and sends one message.
    func sendFramed(_ message: [String: Any],
                    timeout: TimeInterval = TunnelConnection.defaultTimeout) async throws {
        try await send(try LockdownFramer.encode(message), timeout: timeout)
    }

    /// Receives one message: 4-byte prefix, then exactly that many payload bytes.
    ///
    /// The prefix is validated against the 16 MiB guard *before* the payload is
    /// read, so a peer announcing an absurd length costs us one short read rather
    /// than an allocation we cannot honour.
    func receiveFramed(timeout: TimeInterval = TunnelConnection.defaultTimeout) async throws -> LockdownMessage {
        let prefix = try await receiveExactly(LockdownFramer.lengthPrefixSize, timeout: timeout)
        let length = try LockdownFramer.payloadLength(fromPrefix: prefix)
        let payload = try await receiveExactly(length, timeout: timeout)
        return try LockdownMessage(payload: payload)
    }
}

/// The handful of lockdown error strings that have a meaning worth surfacing to
/// the user. Anything unrecognised is reported verbatim rather than hidden.
enum LockdownErrorCode {
    static func describe(_ code: String) -> String {
        switch code {
        case "InvalidHostID":
            return "This iPhone does not recognise the host ID in the pairing record. Pair again."
        case "PasswordProtected":
            return "The device backup password is required before lockdown will pair."
        case "UserDeniedPairing":
            return "Pairing was declined on the iPhone."
        case "PairingDialogResponsePending":
            return "The iPhone is still showing the pairing prompt."
        case "InvalidResponse":
            return "The iPhone rejected the pairing response."
        case "MissingPairRecord":
            return "There is no pairing record for this iPhone. Pair it from Device Setup first."
        case "SessionInactive":
            return "The lockdown session is no longer active."
        case "StartServiceFailed":
            return "The iPhone refused to start the requested service."
        case "ServiceProhibited":
            return "The iPhone prohibits this service for the current pairing."
        case "SSLRequired":
            return "The iPhone requires TLS for this service."
        case "ValidPair":
            return "The pairing record is valid."
        default:
            return code
        }
    }
}
