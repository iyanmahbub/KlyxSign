//
//  LocalTransferServer.swift
//  KlyxSign/Services
//
//  Actor-isolated Network.framework HTTP/1.1 + WebDAV server for LAN transfers.
//  Owns listener lifecycle, connection tracking, session credentials, and all
//  disk/network I/O so `@MainActor` handles UI presentation state only.
//

import Foundation
import KlyxShared
import Network

actor LocalTransferServer {
    struct Snapshot: Sendable {
        let state: LocalTransferService.State
        let token: String
        let pin: String
    }

    typealias StateHandler = @Sendable (LocalTransferService.State, String, String) -> Void
    typealias FileHandler = @Sendable (URL, LANReceivedFile) -> Void

    private static let maxConcurrentConnections = 1
    private static let requestDeadline: TimeInterval = 120

    var state: LocalTransferService.State = .stopped
    var token: String = ""
    var sessionPIN: String = ""
    let onFileAccepted: FileHandler

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    private let queue = DispatchQueue(label: "com.klyxsign.transfer")
    private let onStateChange: StateHandler

    init(onStateChange: @escaping StateHandler,
         onFileAccepted: @escaping FileHandler) {
        self.onStateChange = onStateChange
        self.onFileAccepted = onFileAccepted
    }

    func start(bonjourServiceType: String) async -> Snapshot {
        switch state {
        case .running:
            return Snapshot(state: state, token: token, pin: sessionPIN)
        case .starting:
            await withCheckedContinuation { startWaiters.append($0) }
            return Snapshot(state: state, token: token, pin: sessionPIN)
        case .stopped, .failed:
            break
        }

        publishState(.starting)

        do {
            let newToken = try LocalTransferService.makeToken()
            let newPIN = try LocalTransferService.makePIN()
            token = newToken
            sessionPIN = newPIN

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.includePeerToPeer = true

            guard let port = NWEndpoint.Port(rawValue: Klyx.transferPort) else {
                publishState(.failed("The transfer port \(Klyx.transferPort) is not valid."))
                resumeStartWaiters()
                return Snapshot(state: state, token: token, pin: sessionPIN)
            }

            let createdListener = try NWListener(using: params, on: port)
            createdListener.service = NWListener.Service(name: "klyxsign", type: bonjourServiceType)

            createdListener.stateUpdateHandler = { [weak self, weak createdListener] newState in
                guard let self else { return }
                Task {
                    await self.handleListenerState(newState, from: createdListener)
                }
            }

            createdListener.newConnectionHandler = { [weak self, weak createdListener] connection in
                guard let self else {
                    connection.cancel()
                    return
                }
                Task {
                    await self.accept(connection, from: createdListener)
                }
            }

            self.listener = createdListener
            createdListener.start(queue: queue)

            await withCheckedContinuation { startWaiters.append($0) }
        } catch {
            publishState(.failed(error.localizedDescription))
            resumeStartWaiters()
        }
        return Snapshot(state: state, token: token, pin: sessionPIN)
    }

    func stop() {
        listener?.cancel()
        listener = nil
        token = ""
        sessionPIN = ""
        connections.forEach { $0.cancel() }
        connections.removeAll()
        publishState(.stopped)
        resumeStartWaiters()
    }

    // MARK: - Listener & Connection State

    private func handleListenerState(_ newState: NWListener.State, from source: NWListener?) {
        guard let source, listener === source else { return }
        switch newState {
        case .ready:
            let actual = source.port?.rawValue ?? Klyx.transferPort
            publishState(.running(port: actual, token: token))
            resumeStartWaiters()
        case let .failed(error):
            publishState(.failed(error.localizedDescription))
            resumeStartWaiters()
        case .cancelled:
            publishState(.stopped)
            resumeStartWaiters()
        default:
            break
        }
    }

    private func publishState(_ newState: LocalTransferService.State) {
        state = newState
        onStateChange(newState, token, sessionPIN)
    }

    private func resumeStartWaiters() {
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private func accept(_ connection: NWConnection, from source: NWListener?) {
        guard let source, listener === source else {
            connection.cancel()
            return
        }
        guard connections.count < Self.maxConcurrentConnections else {
            connection.start(queue: queue)
            Self.respond(connection, status: 503, body: "Too many concurrent transfers.")
            return
        }

        connections.append(connection)
        connection.stateUpdateHandler = { [weak self, weak connection] newState in
            guard let self, let connection else { return }
            if case .failed = newState {
                Task { await self.drop(connection) }
            }
            if case .cancelled = newState {
                Task { await self.drop(connection) }
            }
        }
        connection.start(queue: queue)

        queue.asyncAfter(deadline: .now() + Self.requestDeadline) { [weak self, weak connection] in
            guard let self, let connection else { return }
            Task { await self.timeout(connection) }
        }

        Self.receive(on: connection, buffer: Data()) { [weak self] request, conn in
            guard let self else {
                conn.cancel()
                return
            }
            Task {
                await self.handle(request, on: conn)
            }
        }
    }

    private func timeout(_ connection: NWConnection) {
        guard connections.contains(where: { $0 === connection }) else { return }
        Self.respond(connection, status: 408, body: "Request timed out.")
        drop(connection)
    }

    private func drop(_ connection: NWConnection) {
        connections.removeAll { $0 === connection }
    }

    // MARK: - HTTP Receiving & Routing

    nonisolated private static func receive(
        on connection: NWConnection,
        buffer: Data,
        onComplete: @escaping @Sendable (HTTPRequest, NWConnection) -> Void
    ) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, isComplete, error in
            var data = buffer
            if let chunk { data.append(chunk) }

            if let error {
                Self.respond(connection, status: 400, body: "Connection error: \(error.localizedDescription)")
                return
            }

            let headerSeparator = Data("\r\n\r\n".utf8)
            if let headerEnd = data.range(of: headerSeparator) {
                guard data.distance(from: data.startIndex, to: headerEnd.lowerBound) <= LocalTransferService.maxHeaderBytes else {
                    Self.respond(connection, status: 431, body: "Request headers are too large.")
                    return
                }
            } else if data.count > LocalTransferService.maxHeaderBytes {
                Self.respond(connection, status: 431, body: "Request headers are too large.")
                return
            }

            if data.count > LocalTransferService.maxRequestBytes {
                Self.respond(connection, status: 413, body: "Upload too large.")
                return
            }

            switch HTTPRequest.parseResult(data) {
            case let .request(request):
                onComplete(request, connection)
            case .malformed:
                Self.respond(connection, status: 400, body: "Malformed or ambiguously framed request.")
            case .tooLarge:
                Self.respond(connection, status: 413, body: "Upload too large.")
            case .needMoreData:
                if isComplete {
                    Self.respond(connection, status: 400, body: "Incomplete request.")
                    return
                }
                Self.receive(on: connection, buffer: data, onComplete: onComplete)
            }
        }
    }

    private func handle(_ request: HTTPRequest, on connection: NWConnection) {
        guard case .running = state, connections.contains(where: { $0 === connection }) else {
            connection.cancel()
            return
        }
        guard let host = request.headers["host"]?.split(separator: ":").first.map(String.init),
              host == Klyx.transferHost || host.hasSuffix(".local") || LocalTransferService.isIPAddress(host) else {
            Self.respond(connection, status: 421, body: "Wrong host. Use http://\(Klyx.transferHost):\(Klyx.transferPort).")
            return
        }

        if LocalTransferService.isWebDAVPath(request.path) {
            handleWebDAV(request, on: connection)
            return
        }

        switch (request.method, request.path) {
        case ("GET", "/"), ("GET", "/upload/\(token)"):
            Self.respond(connection, status: 200, body: LocalTransferService.landingPageHTML(),
                         contentType: "text/html; charset=utf-8")

        case ("GET", "/health"):
            Self.respond(connection, status: 200, body: "ok", contentType: "text/plain")

        case ("POST", let path) where path == "/upload" || path.hasPrefix("/upload/"):
            handleUpload(request, path: path, on: connection)

        default:
            Self.respond(connection, status: 404, body: "Not found.")
        }
    }

    private func handleUpload(_ request: HTTPRequest, path: String, on connection: NWConnection) {
        let tokenOK = path == "/upload/\(token)"
        let pinOK = LocalTransferService.isAuthorized(headers: request.headers, pin: sessionPIN, token: token)
        guard tokenOK || pinOK else {
            Self.respond(connection, status: 401, body: "Enter the 6-digit session PIN shown in KlyxSign.",
                         extraHeaders: ["WWW-Authenticate": "Bearer"])
            return
        }
        let parts = request.multipartParts.filter { !$0.data.isEmpty }
        guard !parts.isEmpty else {
            Self.respond(connection, status: 400, body: "Expected a multipart/form-data file field named 'file'.")
            return
        }

        var saved: [[String: Any]] = []
        var rejected: [String] = []
        for part in parts {
            guard let safeName = LocalTransferService.sanitize(part.filename) else {
                rejected.append(part.filename)
                continue
            }
            guard LocalTransferService.acceptsFile(named: safeName, data: part.data) else {
                rejected.append(safeName)
                continue
            }
            let stagingDirectory = KlyxPaths.stagedIPAs
            let dest = stagingDirectory.appendingPathComponent(safeName)
            do {
                try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
                try part.data.write(to: dest, options: .atomic)
                let digest = LocalTransferService.sha256Hex(of: part.data)
                let summary = LANReceivedFile(
                    id: UUID().uuidString,
                    fileName: safeName,
                    sizeBytes: Int64(part.data.count),
                    sha256Hex: digest,
                    receivedAt: Date(),
                    kind: LocalTransferService.fileKind(named: safeName)
                )
                onFileAccepted(dest, summary)
                saved.append(["name": safeName, "bytes": part.data.count, "sha256": digest])
            } catch {
                rejected.append(safeName)
            }
        }

        if saved.isEmpty {
            Self.respond(connection, status: 415,
                         body: "Only .ipa, .deb, .dylib, .p12 and .mobileprovision files are accepted. Import credentials locally in Files.",
                         contentType: "text/plain; charset=utf-8")
            return
        }

        let payload: [String: Any] = ["saved": saved, "rejected": rejected]
        let json = (try? JSONSerialization.data(withJSONObject: payload, options: [])) ?? Data()
        var headers: [String: String] = [:]
        if saved.count == 1, let only = saved.first, let digest = only["sha256"] as? String {
            headers["X-Klyx-SHA256"] = digest
        }
        let jsonBody = String(bytes: json, encoding: .utf8) ?? "{}"
        Self.respond(connection, status: 200, body: jsonBody,
                     contentType: "application/json; charset=utf-8", extraHeaders: headers)
    }
}
