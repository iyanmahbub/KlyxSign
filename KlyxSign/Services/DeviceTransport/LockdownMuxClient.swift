//
//  LockdownMuxClient.swift
//  KlyxSign/Services/DeviceTransport
//
//  Clean-room Swift Network.framework client for Apple Lockdown, AFC
//  (`com.apple.afc`), and `com.apple.mobile.installation_proxy` over the
//  paired device tunnel on iOS 16.0+.
//

import Foundation
import Network

// MARK: - Lockdown, AFC & InstallationProxy Client

enum LockdownMuxClient {

    struct ServiceDescriptor: Sendable {
        var port: UInt16
        var enableServiceSSL: Bool
    }

    static func checkReachability(
        pairing: LockdownPairingRecord,
        address: String,
        port: UInt16
    ) async throws -> String {
        #if targetEnvironment(simulator)
        throw KlyxDeviceTransportError.simulatorUnavailable
        #else
        let session = try await openAuthenticatedLockdown(pairing: pairing, address: address, port: port)
        defer { session.close() }

        try await session.sendPlist([
            "Label": "KlyxSign",
            "Request": "GetValue"
        ])
        let values = try await session.receivePlist()
        if let err = values["Error"] as? String {
            throw KlyxDeviceTransportError.protocolError(err)
        }
        let info = (values["Value"] as? [String: Any]) ?? values
        let deviceName = (info["DeviceName"] as? String) ?? "iPhone"
        let productVersion = (info["ProductVersion"] as? String) ?? "iOS"
        return "\(deviceName) (\(productVersion)) ready"
        #endif
    }

    static func installIPA(
        at ipaURL: URL,
        pairing: LockdownPairingRecord,
        address: String,
        port: UInt16,
        progress: @escaping @Sendable (Int, String) -> Void
    ) async throws {
        #if targetEnvironment(simulator)
        throw KlyxDeviceTransportError.simulatorUnavailable
        #else
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw KlyxDeviceTransportError.afcFailed("Signed IPA file does not exist at \(ipaURL.lastPathComponent).")
        }

        progress(2, "tunnel")
        let afcDescriptor = try await startLockdownService(
            named: "com.apple.afc",
            pairing: pairing,
            address: address,
            port: port
        )

        let stagingRelativePath = "PublicStaging/\(UUID().uuidString).ipa"
        try await uploadPackageViaAFC(
            localIPA: ipaURL,
            remotePath: stagingRelativePath,
            descriptor: afcDescriptor,
            pairing: pairing,
            address: address,
            progress: progress
        )

        progress(65, "install")
        let installDescriptor = try await startLockdownService(
            named: "com.apple.mobile.installation_proxy",
            pairing: pairing,
            address: address,
            port: port
        )

        try await performInstallationProxyInstall(
            remotePath: stagingRelativePath,
            descriptor: installDescriptor,
            pairing: pairing,
            address: address,
            progress: progress
        )
        progress(100, "done")
        #endif
    }

    // MARK: - Lockdown Session & Service Start

    private static func openAuthenticatedLockdown(
        pairing: LockdownPairingRecord,
        address: String,
        port: UInt16
    ) async throws -> LockdownStreamConnection {
        let plain = try LockdownStreamConnection(host: address, port: port)
        try await plain.connect()

        try await plain.sendPlist([
            "Label": "KlyxSign",
            "Request": "QueryType"
        ])
        _ = try await plain.receivePlist()

        if pairing.kind == .remotePairing {
            return plain
        }

        try await plain.sendPlist([
            "Label": "KlyxSign",
            "Request": "StartSession",
            "HostID": pairing.hostID,
            "SystemBUID": pairing.systemBUID
        ])
        let sessionReply = try await plain.receivePlist()
        if let err = sessionReply["Error"] as? String {
            plain.close()
            throw KlyxDeviceTransportError.protocolError("StartSession failed: \(err)")
        }

        let enableSSL = (sessionReply["EnableSessionSSL"] as? Bool) ?? false
        guard enableSSL else {
            return plain
        }
        plain.close()

        let tlsOptions = try pairing.makeTLSOptions()
        let tlsConn = try LockdownStreamConnection(host: address, port: port, tlsOptions: tlsOptions)
        try await tlsConn.connect()
        return tlsConn
    }

    private static func startLockdownService(
        named serviceName: String,
        pairing: LockdownPairingRecord,
        address: String,
        port: UInt16
    ) async throws -> ServiceDescriptor {
        let control = try await openAuthenticatedLockdown(pairing: pairing, address: address, port: port)
        defer { control.close() }

        try await control.sendPlist([
            "Label": "KlyxSign",
            "Request": "StartService",
            "Service": serviceName
        ])
        let response = try await control.receivePlist()
        if let err = response["Error"] as? String {
            throw KlyxDeviceTransportError.protocolError("StartService(\(serviceName)) failed: \(err)")
        }
        guard let rawPort = response["Port"] as? Int,
              rawPort > 0,
              rawPort <= Int(UInt16.max) else {
            throw KlyxDeviceTransportError.protocolError("StartService(\(serviceName)) returned no valid port.")
        }
        let sslEnabled = (response["EnableServiceSSL"] as? Bool) ?? false
        return ServiceDescriptor(port: UInt16(rawPort), enableServiceSSL: sslEnabled)
    }

    // MARK: - AFC Upload

    // swiftlint:disable:next function_parameter_count
    private static func uploadPackageViaAFC(
        localIPA: URL,
        remotePath: String,
        descriptor: ServiceDescriptor,
        pairing: LockdownPairingRecord,
        address: String,
        progress: @escaping @Sendable (Int, String) -> Void
    ) async throws {
        let tlsOptions = descriptor.enableServiceSSL ? (try? pairing.makeTLSOptions()) : nil
        let afc = try LockdownStreamConnection(host: address, port: descriptor.port, tlsOptions: tlsOptions)
        try await afc.connect()
        defer { afc.close() }

        var packetNum: UInt64 = 1
        try await sendAFCMakeDir(on: afc, path: "PublicStaging", packetNum: &packetNum)
        let handle = try await sendAFCFileOpen(on: afc, path: remotePath, packetNum: &packetNum)

        let fileSize = (try? FileManager.default.attributesOfItem(atPath: localIPA.path)[.size] as? Int64) ?? 1
        let totalBytes = max(Int64(1), fileSize)
        let reader = try FileHandle(forReadingFrom: localIPA)
        defer { try? reader.close() }

        var uploadedBytes: Int64 = 0
        let chunkSize = 64 * 1024
        while let chunk = try reader.read(upToCount: chunkSize), !chunk.isEmpty {
            try await sendAFCFileWrite(on: afc, handle: handle, chunk: chunk, packetNum: &packetNum)
            uploadedBytes += Int64(chunk.count)
            let scaled = 5 + Int((Double(uploadedBytes) / Double(totalBytes)) * 55.0)
            progress(min(60, max(5, scaled)), "upload")
        }

        try await sendAFCFileClose(on: afc, handle: handle, packetNum: &packetNum)
    }

    private static func sendAFCMakeDir(
        on conn: LockdownStreamConnection,
        path: String,
        packetNum: inout UInt64
    ) async throws {
        var buffer = [UInt8](repeating: 0, count: 512)
        var written = 0
        let current = packetNum
        packetNum += 1
        let rc = path.withCString { cPath in
            klyx_afc_build_make_dir(current, cPath, &buffer, buffer.count, &written)
        }
        guard rc == 0 else {
            throw KlyxDeviceTransportError.afcFailed("Could not encode AFC MakeDir packet.")
        }
        try await conn.sendAll(Data(buffer.prefix(written)))
        _ = try await readAFCReply(on: conn)
    }

    private static func sendAFCFileOpen(
        on conn: LockdownStreamConnection,
        path: String,
        packetNum: inout UInt64
    ) async throws -> UInt64 {
        var buffer = [UInt8](repeating: 0, count: 1024)
        var written = 0
        let current = packetNum
        packetNum += 1
        let rc = path.withCString { cPath in
            klyx_afc_build_file_open(current, UInt64(KLYX_AFC_FOPEN_WRONLY), cPath, &buffer, buffer.count, &written)
        }
        guard rc == 0 else {
            throw KlyxDeviceTransportError.afcFailed("Could not encode AFC FileOpen packet.")
        }
        try await conn.sendAll(Data(buffer.prefix(written)))
        let reply = try await readAFCReply(on: conn)
        guard reply.operation == UInt64(KLYX_AFC_OP_FILE_OPEN_RES), reply.payload.count >= 8 else {
            throw KlyxDeviceTransportError.afcFailed("Device rejected opening staging file.")
        }
        var fileHandle: UInt64 = 0
        for idx in 0..<8 {
            fileHandle |= UInt64(reply.payload[reply.payload.startIndex + idx]) << (UInt64(idx) * 8)
        }
        return fileHandle
    }

    private static func sendAFCFileWrite(
        on conn: LockdownStreamConnection,
        handle: UInt64,
        chunk: Data,
        packetNum: inout UInt64
    ) async throws {
        var headerBuf = [UInt8](repeating: 0, count: Int(KLYX_AFC_HEADER_SIZE) + 8)
        var written = 0
        let current = packetNum
        packetNum += 1
        let rc = klyx_afc_build_file_write_header(current, handle, chunk.count, &headerBuf, headerBuf.count, &written)
        guard rc == 0 else {
            throw KlyxDeviceTransportError.afcFailed("Could not encode AFC FileWrite header.")
        }
        var packet = Data(capacity: written + chunk.count)
        packet.append(contentsOf: headerBuf.prefix(written))
        packet.append(chunk)
        try await conn.sendAll(packet)
        let reply = try await readAFCReply(on: conn)
        try verifyAFCStatus(reply)
    }

    private static func sendAFCFileClose(
        on conn: LockdownStreamConnection,
        handle: UInt64,
        packetNum: inout UInt64
    ) async throws {
        var buffer = [UInt8](repeating: 0, count: Int(KLYX_AFC_HEADER_SIZE) + 8)
        var written = 0
        let current = packetNum
        packetNum += 1
        let rc = klyx_afc_build_file_close(current, handle, &buffer, buffer.count, &written)
        guard rc == 0 else {
            throw KlyxDeviceTransportError.afcFailed("Could not encode AFC FileClose packet.")
        }
        try await conn.sendAll(Data(buffer.prefix(written)))
        let reply = try await readAFCReply(on: conn)
        try verifyAFCStatus(reply)
    }

    private static func readAFCReply(
        on conn: LockdownStreamConnection
    ) async throws -> (operation: UInt64, payload: Data) {
        let headerBytes = try await conn.receiveExact(Int(KLYX_AFC_HEADER_SIZE))
        var parsed = KlyxAFCHeader(entire_length: 0, this_length: 0, packet_num: 0, operation: 0)
        let rc = headerBytes.withUnsafeBytes { rawPtr -> Int32 in
            guard let base = rawPtr.bindMemory(to: UInt8.self).baseAddress else { return -1 }
            return klyx_afc_decode_header(base, headerBytes.count, &parsed)
        }
        guard rc == 0 else {
            throw KlyxDeviceTransportError.afcFailed("Invalid AFC response header.")
        }
        let trailingLen = Int(parsed.entire_length - UInt64(KLYX_AFC_HEADER_SIZE))
        let payload = trailingLen > 0 ? try await conn.receiveExact(trailingLen) : Data()
        return (parsed.operation, payload)
    }

    private static func verifyAFCStatus(_ reply: (operation: UInt64, payload: Data)) throws {
        guard reply.operation == UInt64(KLYX_AFC_OP_STATUS), reply.payload.count >= 8 else {
            throw KlyxDeviceTransportError.afcFailed("Unexpected AFC response opcode \(reply.operation).")
        }
        var code: UInt64 = 0
        for idx in 0..<8 {
            code |= UInt64(reply.payload[reply.payload.startIndex + idx]) << (UInt64(idx) * 8)
        }
        guard code == UInt64(KLYX_AFC_E_SUCCESS) else {
            throw KlyxDeviceTransportError.afcFailed("AFC returned status error \(code).")
        }
    }

    // MARK: - mobile.installation_proxy Stream

    private static func performInstallationProxyInstall(
        remotePath: String,
        descriptor: ServiceDescriptor,
        pairing: LockdownPairingRecord,
        address: String,
        progress: @escaping @Sendable (Int, String) -> Void
    ) async throws {
        let tlsOptions = descriptor.enableServiceSSL ? (try? pairing.makeTLSOptions()) : nil
        let proxy = try LockdownStreamConnection(host: address, port: descriptor.port, tlsOptions: tlsOptions)
        try await proxy.connect(timeoutSeconds: 15.0)
        defer { proxy.close() }

        try await proxy.sendPlist([
            "Command": "Install",
            "PackagePath": remotePath,
            "ClientOptions": [
                "PackageType": "Developer"
            ]
        ])

        while true {
            let event = try await proxy.receivePlist()
            if let errorName = event["Error"] as? String {
                let description = (event["ErrorDescription"] as? String) ?? errorName
                throw KlyxDeviceTransportError.installationFailed("\(errorName): \(description)")
            }
            if let status = event["Status"] as? String {
                if status == "Complete" {
                    return
                }
                let rawPercent = (event["PercentComplete"] as? Int) ?? 0
                let scaled = 65 + Int((Double(min(100, max(0, rawPercent))) / 100.0) * 34.0)
                progress(min(99, scaled), "install")
            }
        }
    }
}
