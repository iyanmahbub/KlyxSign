//
//  AppInstallerTransport.swift
//  KlyxSign
//
//  Installs a signed IPA through the pairing tunnel: upload it into the device's
//  `PublicStaging` over AFC, then ask `com.apple.mobile.installation_proxy` to
//  install it, streaming progress the whole way.
//
//  Why two services
//  ---------------
//  They do different jobs and neither can do the other's. AFC is the device's
//  user-facing file service: it is how a package gets *onto* the phone.
//  installation_proxy is the system service that verifies, unpacks and registers
//  an app: it is how a package becomes an installed app. Lockdown starts each one
//  with `StartService` and hands back a port; we then dial that port through the
//  same tunnel. This is the install path that works with free Apple ID profiles,
//  which over-the-air installs refuse.
//
//  AFC framing
//  -----------
//  AFC is not length-prefixed the way lockdown is. Every packet is a 40-byte
//  binary header — the ASCII magic `CFA6LPAA`, two 64-bit lengths, a packet
//  number that doubles as the file handle, and the operation code — followed by
//  that packet's payload. A reply is a run of `DATA` packets terminated by a
//  `STATUS` packet whose 8-byte payload is the error code.
//
//  Nothing here invents trust: the IPA is the one the signer produced, the
//  staging name is ours, and the device decides what it accepts.
//

import Foundation
import KlyxShared

// MARK: - Framing

enum AFCFramingError: LocalizedError, Equatable {
    case badMagic
    case shortHeader
    case invalidPacketLength(UInt64)
    case device(AFCDeviceFailure)

    var errorDescription: String? {
        switch self {
        case .badMagic:
            return "AFC sent a packet without the CFA6LPAA magic."
        case .shortHeader:
            return "An AFC packet header arrived incomplete."
        case .invalidPacketLength(let length):
            return "AFC announced an invalid packet length (\(length))."
        case .device(let failure):
            return failure.localizedDescription
        }
    }
}

struct AFCDeviceFailure: LocalizedError, Equatable {
    let operation: AFCOperation
    let status: UInt64

    var errorDescription: String? {
        "AFC \(String(describing: operation)) failed: \(AFCStatus.describe(status))"
    }
}

/// One AFC packet: the 40-byte header, plus whatever follows it.
struct AFCPacket {
    var entireLength: UInt64
    var thisLength: UInt64
    var packetNumber: UInt64
    var operation: AFCOperation

    /// Payload bytes that follow *this* packet's header.
    var payloadLength: Int { Int(thisLength) - AFCPacketCodec.headerSize }
}

enum AFCPacketCodec {

    static let magic: [UInt8] = Array("CFA6LPAA".utf8)
    static let magicSize = 8
    static let headerSize = 40

    /// Builds a request packet: header plus payload, in one buffer.
    static func encode(operation: AFCOperation,
                       packetNumber: UInt64,
                       payload: Data = Data()) -> Data {
        let total = UInt64(headerSize + payload.count)
        var packet = Data(capacity: Int(total))
        packet.append(contentsOf: magic)
        appendUInt64(&packet, total)
        appendUInt64(&packet, total)
        appendUInt64(&packet, packetNumber)
        appendUInt64(&packet, operation.rawValue)
        packet.append(payload)
        return packet
    }

    /// Parses a 40-byte header already read off the wire.
    static func decode(header: Data) throws -> AFCPacket {
        guard header.count >= headerSize else { throw AFCFramingError.shortHeader }
        let bytes = [UInt8](header.prefix(headerSize))
        guard Array(bytes[0..<magicSize]) == magic else { throw AFCFramingError.badMagic }
        let entire = readUInt64(bytes, at: 8)
        let length = readUInt64(bytes, at: 16)
        let number = readUInt64(bytes, at: 24)
        guard let operation = AFCOperation(rawValue: readUInt64(bytes, at: 32)) else {
            throw AFCFramingError.invalidPacketLength(readUInt64(bytes, at: 32))
        }
        guard length >= UInt64(headerSize), length <= entire || entire == 0 else {
            throw AFCFramingError.invalidPacketLength(length)
        }
        return AFCPacket(entireLength: entire,
                         thisLength: length,
                         packetNumber: number,
                         operation: operation)
    }

    /// The 8-byte `STATUS` payload. The device writes it in its own byte order,
    /// so a value that is implausible as little-endian is re-read as big-endian
    /// rather than reported as a nonsense error code.
    static func statusCode(from payload: Data) -> UInt64 {
        guard payload.count >= 8 else { return .max }
        let bytes = [UInt8](payload.prefix(8))
        let little = bytes.enumerated().reduce(UInt64(0)) { $0 | (UInt64($1.element) << (8 * UInt64($1.offset))) }
        if little <= 0xFF { return little }
        let big = bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return big <= 0xFF ? big : little
    }

    /// The 8-byte handle returned by `FILE_OPEN`.
    static func handle(from payload: Data) -> UInt64? {
        guard payload.count >= 8 else { return nil }
        let bytes = [UInt8](payload.prefix(8))
        let little = bytes.enumerated().reduce(UInt64(0)) { $0 | (UInt64($1.element) << (8 * UInt64($1.offset))) }
        return little == 0 ? bytes.reduce(UInt64(0)) { ($0 << 8) | UInt64($1) } : little
    }

    /// `FILE_OPEN` payload: the mode as 8 bytes in the device's byte order,
    /// followed by a NUL-terminated path.
    static func fileOpenPayload(mode: AFCOpenMode, path: String) -> Data {
        var payload = Data(capacity: 8 + path.utf8.count + 1)
        appendUInt64(&payload, mode.rawValue)
        payload.append(contentsOf: path.utf8)
        payload.append(0)
        return payload
    }

    /// `MAKE_DIR` / `READ_DIR` payload: a NUL-terminated path.
    static func pathPayload(_ path: String) -> Data {
        var payload = Data(path.utf8)
        payload.append(0)
        return payload
    }

    /// Directory listings arrive as one NUL-separated blob.
    static func entries(from data: Data) -> [String] {
        data.split(separator: 0, omittingEmptySubsequences: true)
            .compactMap { String(data: Data($0), encoding: .utf8) }
    }

    // MARK: Internals

    /// Lengths and operation codes go on the wire big-endian; the little-endian
    /// helpers above are only for the *payload* fields the device fills in.
    private static func appendUInt64(_ data: inout Data, _ value: UInt64) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    private static func readUInt64(_ bytes: [UInt8], at index: Int) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 | (UInt64(bytes[index + $1]) << (8 * UInt64(7 - $1))) }
    }
}

// MARK: - AFC client

/// A minimal AFC client: exactly the operations an IPA upload needs.
final class AFCClient {
    private let link: TunnelConnection

    /// How long one AFC round trip may take.
    static let ioTimeout: TimeInterval = 15

    /// Upload block size. Kept well below the device's maximum packet size so a
    /// picky build cannot refuse it; the cost is a few extra round trips.
    static let chunkSize = 256 * 1024

    init(link: TunnelConnection) {
        self.link = link
    }

    /// Creates a directory, tolerating the one outcome that is not a failure:
    /// the directory already existing.
    func makeDirectory(_ path: String) async throws {
        let status = try await perform(.makeDirectory, handle: 0,
                                       payload: AFCPacketCodec.pathPayload(path))
        guard status != AFCStatus.success else { return }
        guard status == AFCStatus.objectExists || status == AFCStatus.directoryDoesNotExist else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .makeDirectory, status: status))
        }
    }

    /// Opens a file and returns the handle the device assigned.
    func openFile(_ path: String, mode: AFCOpenMode) async throws -> UInt64 {
        let reply = try await exchange(.fileOpen, handle: 0,
                                       payload: AFCPacketCodec.fileOpenPayload(mode: mode, path: path))
        guard reply.status == AFCStatus.success else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .fileOpen, status: reply.status))
        }
        guard let handle = AFCPacketCodec.handle(from: reply.statusPayload) else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .fileOpen, status: .max))
        }
        return handle
    }

    func write(_ data: Data, to handle: UInt64) async throws {
        guard !data.isEmpty else { return }
        let status = try await perform(.write, handle: handle, payload: data)
        guard status == AFCStatus.success else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .write, status: status))
        }
    }

    func close(_ handle: UInt64) async throws {
        let status = try await perform(.close, handle: handle, payload: Data())
        guard status == AFCStatus.success else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .close, status: status))
        }
    }

    func fileSize(of handle: UInt64) async throws -> UInt64 {
        let reply = try await exchange(.fileSize, handle: handle, payload: Data())
        guard reply.status == AFCStatus.success else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .fileSize, status: reply.status))
        }
        return AFCPacketCodec.handle(from: reply.statusPayload) ?? 0
    }

    func readDirectory(_ path: String) async throws -> [String] {
        let reply = try await exchange(.readDirectory, handle: 0,
                                       payload: AFCPacketCodec.pathPayload(path))
        guard reply.status == AFCStatus.success || reply.status == AFCStatus.endOfData else {
            throw AFCFramingError.device(AFCDeviceFailure(operation: .readDirectory, status: reply.status))
        }
        return AFCPacketCodec.entries(from: reply.data)
    }

    // MARK: Internals

    private struct Reply {
        var status: UInt64
        /// Payload of the terminating STATUS packet. FILE_OPEN and FILE_SIZE put
        /// their answer here rather than in a DATA packet.
        var statusPayload: Data
        /// Everything the DATA packets carried, concatenated in order.
        var data: Data
    }

    private func perform(_ operation: AFCOperation,
                         handle: UInt64,
                         payload: Data) async throws -> UInt64 {
        try await exchange(operation, handle: handle, payload: payload).status
    }

    /// Sends one operation and drains the reply: `DATA` packets are collected in
    /// order until the terminating `STATUS` packet arrives.
    private func exchange(_ operation: AFCOperation,
                          handle: UInt64,
                          payload: Data) async throws -> Reply {
        try await link.send(AFCPacketCodec.encode(operation: operation,
                                                 packetNumber: handle,
                                                 payload: payload),
                            timeout: Self.ioTimeout)
        var collected: Data?
        while true {
            let header = try await link.receiveExactly(AFCPacketCodec.headerSize,
                                                       timeout: Self.ioTimeout)
            let packet = try AFCPacketCodec.decode(header: header)
            let count = max(0, packet.payloadLength)
            let body = count > 0 ? try await link.receiveExactly(count, timeout: Self.ioTimeout) : Data()

            switch packet.operation {
            case .status:
                return Reply(status: AFCPacketCodec.statusCode(from: body),
                             statusPayload: body,
                             data: collected ?? Data())
            case .data:
                if collected == nil { collected = Data() }
                collected?.append(body)
            default:
                // An operation we did not ask for. Its payload is consumed so the
                // stream stays aligned; the terminating STATUS is still ahead.
                continue
            }
        }
    }
}

// MARK: - Installer

/// Uploads and installs one signed IPA through the pairing tunnel.
final class AppInstallerTransport {

    /// Where the device expects to find a package it is asked to install.
    static let stagingDirectory = "/PublicStaging"

    private let pairing: PairingService
    private let record: PairingRecord?

    /// Upload is the slow part, so it owns the first three fifths of the range and
    /// the installation proxy reports the rest.
    private static let uploadCeiling = 60

    init(endpoint: TunnelEndpoint = .localDevVPN, recordURL: URL = PairingRecord.defaultURL) {
        self.pairing = PairingService(endpoint: endpoint, recordURL: recordURL)
        self.record = try? PairingRecord.load(from: recordURL)
    }

    init(pairing: PairingService, record: PairingRecord?) {
        self.pairing = pairing
        self.record = record
    }

    /// Streams `ipa` to the device and installs it. `progress` receives a whole
    /// percentage and a stage name; the stages are the ones the host's Live
    /// Activity already knows how to label.
    func install(ipaAt url: URL, progress: @escaping (Int, String) -> Void) async throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw InstallerError.archiveMissing(url.lastPathComponent)
        }
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let size = (attributes?[.size] as? NSNumber)?.int64Value, size > 0 else {
            throw InstallerError.archiveMissing(url.lastPathComponent)
        }

        progress(0, "tunnel")
        try await pairing.openSession(record: record)
        defer { Task { await pairing.stopSession() } }

        let afcHandle = try await pairing.startService(LockdownService.afc)
        let afcLink = try await pairing.openServiceConnection(afcHandle, record: record)
        defer { afcLink.cancel() }

        let staged = Self.stagingPath(for: url)
        let afc = AFCClient(link: afcLink)
        try await afc.makeDirectory(Self.stagingDirectory)

        progress(1, "upload")
        try await upload(url, size: size, to: staged, over: afc, progress: progress)

        let proxyHandle = try await pairing.startService(LockdownService.installationProxy)
        let proxyLink = try await pairing.openServiceConnection(proxyHandle, record: record)
        defer { proxyLink.cancel() }

        progress(Self.uploadCeiling + 1, "install")
        try await runInstallation(packagePath: staged, over: proxyLink, progress: progress)
        progress(100, "done")
    }

    // MARK: Upload

    private func upload(_ url: URL,
                        size: Int64,
                        to path: String,
                        over afc: AFCClient,
                        progress: @escaping (Int, String) -> Void) async throws {
        let handle = try await afc.openFile(path, mode: .writeOnly)
        do {
            let handleReader = try FileHandle(forReadingFrom: url)
            defer { try? handleReader.close() }

            var sent: Int64 = 0
            while true {
                try Task.checkCancellation()
                guard let chunk = try handleReader.read(upToCount: AFCClient.chunkSize), !chunk.isEmpty else {
                    break
                }
                try await afc.write(chunk, to: handle)
                sent += Int64(chunk.count)
                let fraction = size > 0 ? Double(sent) / Double(size) : 0
                let percent = 1 + Int((Double(Self.uploadCeiling - 1) * min(1, fraction)).rounded(.down))
                progress(min(percent, Self.uploadCeiling), "upload")
            }
            try await afc.close(handle)
        } catch {
            _ = try? await afc.close(handle)
            throw error
        }
    }

    // MARK: Installation

    /// Sends the install command and streams the proxy's status messages until it
    /// reports completion or an error.
    private func runInstallation(packagePath: String,
                                 over link: TunnelConnection,
                                 progress: @escaping (Int, String) -> Void) async throws {
        for command in ["Install", "Upgrade"] {
            let request: [String: Any] = [
                LockdownKey.command: command,
                "PackagePath": packagePath,
                "ClientOptions": ["ApplicationType": "User"]
            ]
            try await link.sendFramed(request, timeout: Self.installTimeout)

            var lastStatus = ""
            while true {
                try Task.checkCancellation()
                let reply: LockdownMessage
                do {
                    reply = try await link.receiveFramed(timeout: Self.installTimeout)
                } catch TunnelError.timedOut {
                    throw InstallerError.installTimedOut(lastStatus)
                }
                if let error = reply.error, !error.isEmpty {
                    if Self.isAlreadyInstalled(error), command == "Install" {
                        break
                    }
                    throw InstallerError.installFailed(error, detail: reply.errorDetail)
                }
                let status = reply.status ?? ""
                lastStatus = status
                if status == "Complete" { return }
                progress(Self.installPercent(for: reply), Self.installStage(for: status))
            }
        }
        throw InstallerError.installFailed("the package is already installed and could not be upgraded",
                                           detail: nil)
    }

    // MARK: Stage mapping

    static func stagingPath(for url: URL) -> String {
        let name = "\(UUID().uuidString)-\(url.lastPathComponent)"
        return stagingDirectory + "/" + name
    }

    static func isAlreadyInstalled(_ error: String) -> Bool {
        let lowered = error.lowercased()
        return lowered.contains("alreadyinstalled") || lowered.contains("already installed")
    }

    static func installPercent(for reply: LockdownMessage) -> Int {
        let base = uploadCeiling
        let span = 99 - base
        if let percent = reply.percent {
            return base + Int((Double(span) * Double(max(0, min(100, percent))) / 100).rounded(.down))
        }
        return base + span / 2
    }

    static func installStage(for status: String) -> String {
        switch status.lowercased() {
        case "complete", "installed":
            return "done"
        case "installingapplication", "installing", "receiving":
            return "install"
        case "":
            return "install"
        default:
            return "preflight"
        }
    }

    private static let installTimeout: TimeInterval = 30
}

// MARK: - Errors

enum InstallerError: LocalizedError, Equatable {
    case archiveMissing(String)
    case installFailed(String, detail: String?)
    case installTimedOut(String)

    var errorDescription: String? {
        switch self {
        case .archiveMissing(let name):
            return "\(name) is missing or empty, so there is nothing to install."
        case .installFailed(let reason, let detail):
            if let detail, !detail.isEmpty { return "Installation failed: \(reason) (\(detail))" }
            return "Installation failed: \(reason)"
        case .installTimedOut(let stage):
            let detail = stage.isEmpty ? "" : " after reporting \(stage)"
            return "The installation proxy stopped answering\(detail)."
        }
    }
}
