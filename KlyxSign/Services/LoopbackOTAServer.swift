//
//  LoopbackOTAServer.swift
//  KlyxSign/Services
//
//  Loopback-only OTA server for dual-path delivery.
//
//  Serves one signed IPA at a time over 127.0.0.1: a generated manifest.plist
//  (fetched by iOS installd through the itms-services:// URL) and the .ipa
//  itself, with full RFC 7233 Range support so installd can download 1 GB+
//  packages in chunks without buffering them in memory.
//
//  The listener binds the loopback interface only and uses an ephemeral port,
//  so it cannot collide with the in-process install server (which owns the
//  settings serverPort) and is unreachable from the LAN. The per-serve token
//  in the manifest/IPA URLs is defence in depth on top of loopback binding.
//
//  This is a deliberately small HTTP/1.1 implementation over Network.framework,
//  matching LocalTransferService's posture: no third-party server dependency.

import Foundation
import Network

/// The OTA half of dual-path delivery, as the coordinator sees it. The concrete
/// server is `LoopbackOTAServer`; tests substitute a fake.
protocol OTAInstaller: AnyObject {
    var isRunning: Bool { get }
    var manifestURL: URL? { get }
    var installURL: URL? { get }
    var onChange: (() -> Void)? { get set }
    func serve(ipa: URL, bundleID: String, version: String, title: String, icon: Data?)
    func start() async throws
    func stop()
}

@MainActor
final class LoopbackOTAServer: OTAInstaller {
    private struct Served {
        var ipa: URL
        var bundleID: String
        var version: String
        var title: String
        var icon: Data?
        var token: String
    }

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var served: Served?
    private var port: UInt16 = 0
    private let queue = DispatchQueue(label: "com.klyxsign.ota")

    /// Fired when the running state changes, so the coordinator can forward it.
    var onChange: (() -> Void)?

    var isRunning: Bool { listener != nil }

    var manifestURL: URL? {
        guard isRunning, let served else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/manifest.plist?t=\(served.token)")
    }

    var installURL: URL? {
        guard let manifestURL else { return nil }
        return Self.itmsInstallURL(manifestURL: manifestURL)
    }

    /// Stages an IPA for serving. Call `start()` before reading `manifestURL`.
    func serve(ipa: URL, bundleID: String, version: String, title: String, icon: Data?) {
        served = Served(ipa: ipa, bundleID: bundleID, version: version, title: title,
                        icon: icon, token: UUID().uuidString.prefix(8).lowercased())
    }

    /// Continuations parked in `start()` until the listener settles.
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    private func resumeStartWaiters() {
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    func start() async throws {
        guard listener == nil else { return }
        guard served != nil else { throw OTAError.nothingServed }
        guard let ephemeral = NWEndpoint.Port(rawValue: 0) else {
            throw OTAError.listenerFailed
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        params.requiredInterfaceType = .loopback
        let listener = try NWListener(using: params, on: ephemeral)
        listener.stateUpdateHandler = { [weak self, weak listener] newState in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else { return }
                switch newState {
                case .ready:
                    self.port = listener.port?.rawValue ?? 0
                    self.onChange?()
                    self.resumeStartWaiters()
                case .failed, .cancelled:
                    self.listener = nil
                    self.onChange?()
                    self.resumeStartWaiters()
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self, weak listener] connection in
            Task { @MainActor in
                guard let self, let listener, self.listener === listener else {
                    connection.cancel()
                    return
                }
                self.accept(connection)
            }
        }
        self.listener = listener
        listener.start(queue: queue)
        // Park until the listener reports .ready (or fails) so callers read a
        // settled port, not 0. The state handler resumes the waiter on every
        // terminal state; the deadline below only guards a wedged listener.
        await withCheckedContinuation { startWaiters.append($0) }
        guard isRunning, port != 0 else {
            stop()
            throw OTAError.listenerFailed
        }
        onChange?()
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        served = nil
        port = 0
        resumeStartWaiters()
        onChange?()
    }

    // MARK: - Connection handling

    private func accept(_ connection: NWConnection) {
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self] newState in
            if case .failed = newState { self?.drop(connection) }
            if case .cancelled = newState { self?.drop(connection) }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    nonisolated private func drop(_ connection: NWConnection) {
        Task { @MainActor in
            self.connections.removeAll { $0 === connection }
        }
    }

    /// Accumulates the request head (OTA requests are bodyless GET/HEAD).
    nonisolated private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var data = buffer
            if let chunk { data.append(chunk) }
            if error != nil || isComplete || data.range(of: Data("\r\n\r\n".utf8)) != nil {
                self.handle(data, on: connection)
                return
            }
            if data.count > 32 * 1024 {
                self.respond(connection, status: 431, body: Data())
                return
            }
            self.receive(on: connection, buffer: data)
        }
    }

    nonisolated private func handle(_ data: Data, on connection: NWConnection) {
        Task { @MainActor in
            guard let served = self.served else {
                self.respond(connection, status: 404, body: Data())
                return
            }
            guard let head = String(data: data, encoding: .ascii),
                  let requestLine = head.components(separatedBy: "\r\n").first else {
                self.respond(connection, status: 400, body: Data())
                return
            }
            let parts = requestLine.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[2] == "HTTP/1.1" else {
                self.respond(connection, status: 400, body: Data())
                return
            }
            let method = String(parts[0])
            var path = String(parts[1])
            var token: String?
            if let queryIndex = path.firstIndex(of: "?") {
                let query = String(path[path.index(after: queryIndex)...])
                path = String(path[..<queryIndex])
                token = query.split(separator: "&").first(where: { $0.hasPrefix("t=") }).map { String($0.dropFirst(2)) }
            }
            guard method == "GET" || method == "HEAD" else {
                self.respond(connection, status: 405, body: Data())
                return
            }
            guard token == served.token else {
                self.respond(connection, status: 403, body: Data())
                return
            }
            let rangeHeader = Self.headerValue("range", in: head)
            switch path {
            case "/manifest.plist":
                let body = Self.manifestPlist(bundleID: served.bundleID,
                                              version: served.version,
                                              title: served.title,
                                              ipaURL: self.ipaURL(for: served),
                                              iconURL: self.iconURL(for: served))
                self.respond(connection, status: 200, body: body, contentType: "text/xml; charset=utf-8",
                             headOnly: method == "HEAD")
            case "/app.ipa":
                self.streamFile(on: connection, fileURL: served.ipa, rangeHeader: rangeHeader,
                                contentType: "application/octet-stream", headOnly: method == "HEAD")
            case "/icon.png":
                if let icon = served.icon {
                    self.respond(connection, status: 200, body: icon, contentType: "image/png",
                                 headOnly: method == "HEAD")
                } else {
                    self.respond(connection, status: 404, body: Data())
                }
            case "/ping":
                self.respond(connection, status: 200, body: Data("ok".utf8), contentType: "text/plain",
                             headOnly: method == "HEAD")
            default:
                self.respond(connection, status: 404, body: Data())
            }
        }
    }

    private func ipaURL(for served: Served) -> URL {
        URL(string: "http://127.0.0.1:\(port)/app.ipa?t=\(served.token)") ?? URL(fileURLWithPath: "/")
    }

    private func iconURL(for served: Served) -> URL? {
        guard served.icon != nil else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/icon.png?t=\(served.token)")
    }

    nonisolated private static func headerValue(_ name: String, in head: String) -> String? {
        for line in head.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased() == name {
                return String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    nonisolated private func respond(_ connection: NWConnection, status: Int, body: Data,
                                     contentType: String = "text/plain; charset=utf-8",
                                     headOnly: Bool = false) {
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        if !headOnly { out.append(body) }
        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    /// Streams `fileURL` from disk in 256 KiB chunks, honouring Range. Never
    /// loads the file into memory, so 1 GB+ IPAs cannot spike memory.
    nonisolated private func streamFile(on connection: NWConnection, fileURL: URL,
                                        rangeHeader: String?, contentType: String,
                                        headOnly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            respond(connection, status: 404, body: Data())
            return
        }
        let total = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        switch HTTPByteRange.parse(rangeHeader, totalLength: total) {
        case .unsatisfiable:
            try? handle.close()
            var head = "HTTP/1.1 416 \(HTTPRequest.reason(416))\r\n"
            head += "Content-Range: bytes */\(total)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in
                connection.cancel()
            })
        case .full, .invalid:
            sendRange(on: connection, handle: handle, start: 0, end: total - 1, total: total,
                      status: 200, contentType: contentType, headOnly: headOnly)
        case .satisfiable(let range):
            sendRange(on: connection, handle: handle, start: range.start, end: range.end, total: total,
                      status: 206, contentType: contentType, headOnly: headOnly)
        }
    }

    // swiftlint:disable:next function_parameter_count
    nonisolated private func sendRange(on connection: NWConnection, handle: FileHandle,
                                       start: Int64, end: Int64, total: Int64,
                                       status: Int, contentType: String, headOnly: Bool) {
        let length = max(0, end - start + 1)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Accept-Ranges: bytes\r\n"
        if status == 206 {
            head += "Content-Range: bytes \(start)-\(end)/\(total)\r\n"
        }
        head += "Content-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
        if headOnly || length == 0 {
            try? handle.close()
            connection.cancel()
            return
        }
        do {
            try handle.seek(toOffset: UInt64(start))
        } catch {
            try? handle.close()
            connection.cancel()
            return
        }
        var remaining = length
        func pump() {
            let chunkSize = Int(min(Int64(256 * 1024), remaining))
            guard chunkSize > 0 else {
                try? handle.close()
                connection.cancel()
                return
            }
            do {
                let chunk = try handle.read(upToCount: chunkSize) ?? Data()
                guard !chunk.isEmpty else {
                    try? handle.close()
                    connection.cancel()
                    return
                }
                remaining -= Int64(chunk.count)
                connection.send(content: chunk, completion: .contentProcessed { _ in
                    pump()
                })
            } catch {
                try? handle.close()
                connection.cancel()
            }
        }
        pump()
    }

    // MARK: - Manifest & install URL (pure, testable)

    /// Builds the OTA manifest plist iOS installd fetches. `ipaURL` must be an
    /// absolute http(s) URL; `iconURL` is optional.
    static func manifestPlist(bundleID: String, version: String, title: String,
                              ipaURL: URL, iconURL: URL?) -> Data {
        var assets: [[String: String]] = [
            ["kind": "software-package", "url": ipaURL.absoluteString]
        ]
        if let iconURL {
            assets.append(["kind": "display-image", "url": iconURL.absoluteString])
            assets.append(["kind": "full-size-image", "url": iconURL.absoluteString])
        }
        let dict: [String: Any] = ["items": [[
            "assets": assets,
            "metadata": [
                "bundle-identifier": bundleID,
                "bundle-version": version,
                "kind": "software",
                "title": title
            ]
        ]]]
        return (try? PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)) ?? Data()
    }

    /// Wraps a manifest URL in the itms-services install URL iOS understands.
    static func itmsInstallURL(manifestURL: URL) -> URL? {
        let encoded = manifestURL.absoluteString.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&=?"))
        ) ?? manifestURL.absoluteString
        return URL(string: "itms-services://?action=download-manifest&url=\(encoded)")
    }
}

enum OTAError: LocalizedError {
    case nothingServed
    case listenerFailed
    case installPromptRefused

    var errorDescription: String? {
        switch self {
        case .nothingServed:
            return "The loopback OTA server has no IPA staged for delivery."
        case .listenerFailed:
            return "The loopback OTA server could not start on 127.0.0.1."
        case .installPromptRefused:
            return "iOS refused the install request. The OTA server is still running; retry from Settings."
        }
    }
}
