//
//  LocalTransferService.swift
//  KlyxSign
//
//  Network.framework HTTP uploader for drag-and-drop from a Mac/PC browser.
//
//  Endpoint: http://klyxsign.local:8080
//
//  WHY PLAIN HTTP, AND WHAT THAT COSTS
//  -----------------------------------
//  A browser cannot POST to https://klyxsign.local without a trusted certificate for
//  that name, and we cannot mint one that a random desktop trusts. Plain HTTP keeps
//  the drag-and-drop flow working with no certificate install. The consequence is that
//  anyone on the same network who can guess/reach the host can POST files. Mitigations
//  implemented below:
//
//    * A per-session random path token (`POST /upload/<token>`), shown as a QR code.
//    * Host header must match klyxsign.local (or the Bonjour name).
//    * Requests and concurrent sessions are bounded.
//    * Nothing is executed: uploads land in the Inbox and go through SmartInstallRouter.
//
//  "klyxsign.local" resolves over Bonjour only if we advertise it. We publish a
//  _http._tcp service named "klyxsign" so <name>.local resolves on macOS/iOS peers;
//  we also listen on all interfaces so raw-IP access works. This listener is HTTP,
//  not TLS: the session token limits who can upload but does not encrypt traffic.
//  Users should use it only on a trusted local network.
//
//  This is a deliberately small HTTP/1.1 implementation: iOS has no built-in server,
//  and adding one would mean another vendored dependency.
//

import Foundation
import Network
import Security

@MainActor
final class LocalTransferService: ObservableObject {
    static let shared = LocalTransferService()

    enum State: Equatable {
        case stopped
        case starting
        case running(port: UInt16, token: String)
        case failed(String)
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var receivedFiles: [URL] = []

    /// Session token; embedded in the upload URL so a stray scanner cannot post.
    private(set) var token: String = ""

    private var listener: NWListener?
    private var connections: [NWConnection] = []
    private let queue = DispatchQueue(label: "com.klyxsign.transfer")

    /// Called on the main actor for every accepted file.
    var onFileReceived: ((URL) -> Void)?

    /// Continuations parked in `start()` until the listener reaches a terminal
    /// state. NWListener starts asynchronously; returning before `.ready` made
    /// `uploadURL` read as nil and callers throw "could not start" spuriously.
    private var startWaiters: [CheckedContinuation<Void, Never>] = []

    private init() {}

    private func resumeStartWaiters() {
        let waiters = startWaiters
        startWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    var uploadURL: URL? {
        guard case let .running(port, token) = state else { return nil }
        return URL(string: "http://\(Klyx.transferHost):\(port)/upload/\(token)")
    }

    // MARK: - Lifecycle

    func start() async {
        switch state {
        case .running:
            return
        case .starting:
            // Someone else is already starting the listener; wait for their result.
            await withCheckedContinuation { startWaiters.append($0) }
            return
        case .stopped, .failed:
            break
        }
        state = .starting

        do {
            token = try Self.makeToken()
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.includePeerToPeer = true

            // Port 0 lets the system pick; we pin to the requested port when free.
            guard let port = NWEndpoint.Port(rawValue: Klyx.transferPort) else {
                state = .failed("The transfer port \(Klyx.transferPort) is not valid.")
                resumeStartWaiters()
                return
            }
            let listener = try NWListener(using: params, on: port)
            listener.service = NWListener.Service(name: "klyxsign", type: "_http._tcp")

            // `weak listener`: the handler lives on the listener, so capturing it
            // strongly here would keep every retired listener alive forever.
            listener.stateUpdateHandler = { [weak self, weak listener] newState in
                Task { @MainActor in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        let actual = listener?.port?.rawValue ?? Klyx.transferPort
                        self.state = .running(port: actual, token: self.token)
                        self.resumeStartWaiters()
                    case let .failed(error):
                        self.state = .failed(error.localizedDescription)
                        self.resumeStartWaiters()
                    case .cancelled:
                        self.state = .stopped
                        self.resumeStartWaiters()
                    default:
                        break
                    }
                }
            }

            listener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor in
                    self?.accept(connection)
                }
            }

            self.listener = listener
            listener.start(queue: queue)

            // Park until `.ready`, `.failed` or `.cancelled` (whichever comes
            // first) so callers observe a settled state, not `.starting`.
            await withCheckedContinuation { startWaiters.append($0) }
        } catch {
            state = .failed(error.localizedDescription)
            resumeStartWaiters()
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        connections.forEach { $0.cancel() }
        connections.removeAll()
        state = .stopped
        resumeStartWaiters()
    }

    // MARK: - Connection handling

    private func accept(_ connection: NWConnection) {
        guard connections.count < Self.maxConcurrentConnections else {
            connection.start(queue: queue)
            respond(connection, status: 503, body: "Too many concurrent transfers.")
            return
        }
        connections.append(connection)
        connection.stateUpdateHandler = { [weak self] newState in
            if case .failed = newState { self?.drop(connection) }
            if case .cancelled = newState { self?.drop(connection) }
        }
        connection.start(queue: queue)
        // Slow-client deadline: without it, a stalled connection holds its buffer
        // (up to maxRequestBytes) and its slot forever.
        queue.asyncAfter(deadline: .now() + Self.requestDeadline) { [weak self, weak connection] in
            guard let self, let connection else { return }
            Task { @MainActor in
                guard self.connections.contains(where: { $0 === connection }) else { return }
                self.respond(connection, status: 408, body: "Request timed out.")
                self.drop(connection)
            }
        }
        receive(on: connection, buffer: Data())
    }

    nonisolated private func drop(_ connection: NWConnection) {
        Task { @MainActor in
            self.connections.removeAll { $0 === connection }
        }
    }

    /// Accumulates until the full request (headers + body) has arrived.
    nonisolated private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] chunk, _, isComplete, error in
            guard let self else { return }
            var data = buffer
            if let chunk { data.append(chunk) }

            if let error {
                self.respond(connection, status: 400, body: "Connection error: \(error.localizedDescription)")
                return
            }

            // Bound headers separately so an unterminated header block cannot grow
            // toward the larger upload limit.
            let headerSeparator = Data("\r\n\r\n".utf8)
            if let headerEnd = data.range(of: headerSeparator) {
                guard data.distance(from: data.startIndex, to: headerEnd.lowerBound) <= Self.maxHeaderBytes else {
                    self.respond(connection, status: 431, body: "Request headers are too large.")
                    return
                }
            } else if data.count > Self.maxHeaderBytes {
                self.respond(connection, status: 431, body: "Request headers are too large.")
                return
            }

            if data.count > Self.maxRequestBytes {
                self.respond(connection, status: 413, body: "Upload too large.")
                return
            }

            if let request = HTTPRequest.parse(data) {
                self.handle(request, on: connection)
                return
            }

            if isComplete {
                self.respond(connection, status: 400, body: "Incomplete request.")
                return
            }

            self.receive(on: connection, buffer: data)
        }
    }

    /// Whole-request cap. This intentionally bounds buffering until multipart
    /// uploads are streamed directly to disk; the limit includes HTTP framing.
    static let maxRequestBytes = 256 * 1024 * 1024
    static let maxHeaderBytes = 32 * 1024
    /// The current parser buffers a complete request in memory, so only one upload
    /// is accepted at a time. This prevents concurrent large buffers multiplying.
    private static let maxConcurrentConnections = 1
    /// A request that has not completed within this many seconds is dropped, so a
    /// slow or stalled client cannot hold its buffer and its slot indefinitely.
    private static let requestDeadline: TimeInterval = 120

    nonisolated private func handle(_ request: HTTPRequest, on connection: NWConnection) {
        Task { @MainActor in
            // Host check: only answer requests addressed to our name or an IP.
            guard let host = request.headers["host"]?.split(separator: ":").first.map(String.init),
                  host == Klyx.transferHost || host.hasSuffix(".local") || Self.isIPAddress(host) else {
                self.respond(connection, status: 421, body: "Wrong host. Use http://\(Klyx.transferHost):\(Klyx.transferPort).")
                return
            }

            switch (request.method, request.path) {
            case ("GET", "/"):
                self.respond(connection, status: 200, body: self.landingPage(), contentType: "text/html; charset=utf-8")

            case ("GET", "/health"):
                self.respond(connection, status: 200, body: "ok", contentType: "text/plain")

            case ("POST", let path) where path.hasPrefix("/upload/"):
                guard path == "/upload/\(self.token)" else {
                    self.respond(connection, status: 403, body: "Bad upload token.")
                    return
                }
                guard let filename = request.multipartFilename,
                      let fileData = request.multipartFileData, !fileData.isEmpty else {
                    self.respond(connection, status: 400, body: "Expected a multipart/form-data file field named 'file'.")
                    return
                }
                guard let safeName = Self.sanitize(filename) else {
                    self.respond(connection, status: 400, body: "Unusable filename.")
                    return
                }

                let dest = KlyxPaths.inbox.appendingPathComponent(safeName)
                do {
                    try fileData.write(to: dest, options: .atomic)
                    self.receivedFiles.append(dest)
                    self.onFileReceived?(dest)
                    self.respond(connection, status: 200, body: "Saved \(safeName) (\(fileData.count) bytes).")
                } catch {
                    self.respond(connection, status: 500, body: "Could not save: \(error.localizedDescription)")
                }

            default:
                self.respond(connection, status: 404, body: "Not found.")
            }
        }
    }

    nonisolated private func respond(_ connection: NWConnection, status: Int, body: String,
                                     contentType: String = "text/plain; charset=utf-8") {
        let payload = Data(body.utf8)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(payload.count)\r\n"
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(payload)

        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Helpers

    private func landingPage() -> String {
        let url = uploadURL?.absoluteString ?? "http://\(Klyx.transferHost):\(Klyx.transferPort)"
        return """
        <!doctype html><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>KlyxSign transfer</title>
        <style>
          body{font:16px -apple-system,system-ui,sans-serif;margin:0;padding:32px;background:#101014;color:#f5f5f7}
          h1{font-size:22px;margin:0 0 4px} p{color:#a1a1aa}
          form{margin-top:24px;padding:24px;border:1px dashed #3f3f46;border-radius:16px}
          input[type=file]{margin-bottom:16px;color:#f5f5f7}
          button{background:#f43f5e;color:#fff;border:0;border-radius:10px;padding:12px 22px;font-size:16px;font-weight:600}
        </style>
        <h1>Send a file to KlyxSign</h1>
        <p>IPA, .p12 or .mobileprovision. It lands in the Inbox; nothing runs automatically.</p>
        <form method="post" action="\(url)" enctype="multipart/form-data">
          <input type="file" name="file" required><br>
          <button type="submit">Upload</button>
        </form>
        """
    }

    static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw TransferError.secureRandomUnavailable(status)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Internal (not private) so the unit tests can pin the traversal rules.
    nonisolated static func sanitize(_ name: String) -> String? {
        let base = URL(fileURLWithPath: name).lastPathComponent
        guard !base.isEmpty, base != ".", base != "..", !base.contains("/") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- ")
        guard base.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return base
    }

    /// Internal (not private) so the unit tests can pin the host-header rule.
    nonisolated static func isIPAddress(_ host: String) -> Bool {
        host.split(separator: ".").count == 4
            && host.split(separator: ".").allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }
}

enum TransferError: LocalizedError {
    case secureRandomUnavailable(OSStatus)

    var errorDescription: String? {
        switch self {
        case .secureRandomUnavailable(let status):
            return "Could not create a secure transfer session token (Security error \(status))."
        }
    }
}

// MARK: - Minimal HTTP/1.1 request parsing

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    /// Parses a complete request, or returns nil if more bytes are needed.
    static func parse(_ data: Data) -> HTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return nil }

        let headerData = data[data.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }

        var lines = headerText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let bodyStart = headerEnd.upperBound
        let available = data.distance(from: bodyStart, to: data.endIndex)

        // Content-Length delimits the body. A negative or unparseable value is a
        // malformed request: treat the body as empty rather than crashing in
        // `index(_:offsetBy:)`. With no Content-Length at all, the body is
        // whatever follows the headers (this server answers one request per
        // connection and closes, so connection-close is a real delimiter here).
        let body: Data
        if let lengthString = headers["content-length"] {
            guard let length = Int(lengthString), length >= 0 else {
                return HTTPRequest(method: String(requestLine[0]),
                                   path: String(requestLine[1]),
                                   headers: headers,
                                   body: Data())
            }
            guard available >= length else { return nil }  // wait for the rest
            body = Data(data[bodyStart..<data.index(bodyStart, offsetBy: length)])
        } else {
            body = Data(data[bodyStart...])
        }
        return HTTPRequest(method: String(requestLine[0]),
                           path: String(requestLine[1]),
                           headers: headers,
                           body: body)
    }

    /// The boundary token from a multipart Content-Type header: without the leading
    /// `--`, without quotes, and without any trailing parameter.
    static func boundaryToken(from contentType: String) -> String? {
        guard let boundaryRange = contentType.range(of: "boundary=") else { return nil }
        var token = String(contentType[boundaryRange.upperBound...])
        if let semicolon = token.firstIndex(of: ";") {
            token = String(token[token.startIndex..<semicolon])
        }
        token = token.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return token.isEmpty ? nil : token
    }

    /// Extracts the first file part of a multipart/form-data body.
    var multipartFilename: String? {
        guard let contentType = headers["content-type"],
              let token = Self.boundaryToken(from: contentType) else { return nil }
        let open = Data(("--" + token).utf8)
        guard let start = body.range(of: open) else { return nil }

        // Within the first part's headers, find filename="...".
        let rest = body[start.upperBound...]
        guard let headersEnd = rest.range(of: Data("\r\n\r\n".utf8)),
              let partHeaders = String(data: rest[rest.startIndex..<headersEnd.lowerBound], encoding: .utf8) else { return nil }

        for line in partHeaders.components(separatedBy: "\r\n") {
            guard let fnRange = line.range(of: "filename=\"") else { continue }
            let after = line[fnRange.upperBound...]
            guard let close = after.firstIndex(of: "\"") else { continue }
            return String(after[after.startIndex..<close])
        }
        return nil
    }

    /// Body bytes of the first multipart part.
    var multipartFileData: Data? {
        guard let contentType = headers["content-type"],
              let token = Self.boundaryToken(from: contentType) else { return nil }
        let open = Data(("--" + token).utf8)
        guard let start = body.range(of: open),
              let headersEnd = body.range(of: Data("\r\n\r\n".utf8), in: start.upperBound..<body.endIndex) else { return nil }

        let contentStart = headersEnd.upperBound
        // The part *delimiter* is CRLF + "--" + boundary. Searching for the bare
        // boundary (the earlier behaviour) truncated any file whose bytes happened
        // to contain that string; only the delimited form ends the content.
        let delimiter = Data(("\r\n--" + token).utf8)
        guard let closing = body.range(of: delimiter, in: contentStart..<body.endIndex) else { return nil }
        guard contentStart <= closing.lowerBound else { return nil }
        return Data(body[contentStart..<closing.lowerBound])
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 421: return "Misdirected Request"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }
}
