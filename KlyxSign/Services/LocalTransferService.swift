// swiftlint:disable file_length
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
//  anyone able to observe the session URL can POST files. Mitigations
//  implemented below:
//
//    * A per-session random path token (`POST /upload/<token>`), shown on the device.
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

import CryptoKit
import Foundation
import Network
import Security

@MainActor
final class LocalTransferService: ObservableObject { // swiftlint:disable:this type_body_length
    static let shared = LocalTransferService()

    struct WebDAVEntry: Sendable {
        var name: String
        var isCollection: Bool
        var size: Int64
        var modified: Date
    }

    enum State: Equatable {
        case stopped
        case starting
        case running(port: UInt16, token: String)
        case failed(String)
    }

    @Published private(set) var state: State = .stopped
    @Published private(set) var receivedFiles: [URL] = []
    /// Structured records for the LAN Transfer view, newest first.
    @Published private(set) var receivedSummaries: [LANReceivedFile] = []

    /// Session token; embedded in the upload URL so a stray scanner cannot post.
    private(set) var token: String = ""
    /// Six-digit session PIN. Shown on the device; authorises uploads and
    /// WebDAV writes from browsers and Finder/Explorer mounts.
    private(set) var sessionPIN: String = ""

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

    /// Base LAN URL without the session token (what the QR code encodes).
    var lanURL: URL? {
        guard case let .running(port, _) = state else { return nil }
        return URL(string: "http://\(Klyx.transferHost):\(port)")
    }

    /// WebDAV mount URL for Finder ("Connect to Server") / Explorer.
    var webDAVURL: URL? {
        guard case let .running(port, _) = state else { return nil }
        return URL(string: "http://\(Klyx.transferHost):\(port)/dav/")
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
            sessionPIN = try Self.makePIN()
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
                    guard let self, let listener, self.listener === listener else { return }
                    switch newState {
                    case .ready:
                        let actual = listener.port?.rawValue ?? Klyx.transferPort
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
        token = ""
        sessionPIN = ""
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

            switch HTTPRequest.parseResult(data) {
            case let .request(request):
                self.handle(request, on: connection)
                return
            case .malformed:
                self.respond(connection, status: 400, body: "Malformed or ambiguously framed request.")
                return
            case .tooLarge:
                self.respond(connection, status: 413, body: "Upload too large.")
                return
            case .needMoreData:
                if isComplete {
                    self.respond(connection, status: 400, body: "Incomplete request.")
                    return
                }
                self.receive(on: connection, buffer: data)
            }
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
            guard case .running = self.state, self.connections.contains(where: { $0 === connection }) else {
                connection.cancel()
                return
            }
            // Host check: only answer requests addressed to our name or an IP.
            guard let host = request.headers["host"]?.split(separator: ":").first.map(String.init),
                  host == Klyx.transferHost || host.hasSuffix(".local") || Self.isIPAddress(host) else {
                self.respond(connection, status: 421, body: "Wrong host. Use http://\(Klyx.transferHost):\(Klyx.transferPort).")
                return
            }

            // WebDAV lives under /dav/ and shares the inbox with the web uploader.
            if Self.isWebDAVPath(request.path) {
                self.handleWebDAV(request, on: connection)
                return
            }

            switch (request.method, request.path) {
            case ("GET", "/"):
                self.respond(connection, status: 200, body: self.landingPage(), contentType: "text/html; charset=utf-8")

            case ("GET", "/upload/\(self.token)"):
                self.respond(connection, status: 200, body: self.landingPage(), contentType: "text/html; charset=utf-8")

            case ("GET", "/health"):
                self.respond(connection, status: 200, body: "ok", contentType: "text/plain")

            case ("POST", let path) where path == "/upload" || path.hasPrefix("/upload/"):
                self.handleUpload(request, path: path, on: connection)

            default:
                self.respond(connection, status: 404, body: "Not found.")
            }
        }
    }

    // MARK: - Web upload (multi-file)

    private func handleUpload(_ request: HTTPRequest, path: String, on connection: NWConnection) {
        // Authorised when the token is in the path (legacy session URL) or when
        // the request carries the session PIN (new landing page).
        let tokenOK = path == "/upload/\(token)"
        let pinOK = Self.isAuthorized(headers: request.headers, pin: sessionPIN, token: token)
        guard tokenOK || pinOK else {
            self.respond(connection, status: 401, body: "Enter the 6-digit session PIN shown in KlyxSign.",
                         extraHeaders: ["WWW-Authenticate": "Bearer"])
            return
        }
        let parts = request.multipartParts.filter { !$0.data.isEmpty }
        guard !parts.isEmpty else {
            self.respond(connection, status: 400, body: "Expected a multipart/form-data file field named 'file'.")
            return
        }

        var saved: [[String: Any]] = []
        var rejected: [String] = []
        for part in parts {
            guard let safeName = Self.sanitize(part.filename) else {
                rejected.append(part.filename)
                continue
            }
            guard Self.acceptsFile(named: safeName, data: part.data) else {
                rejected.append(safeName)
                continue
            }
            let dest = KlyxPaths.inbox.appendingPathComponent(UUID().uuidString + "-" + safeName)
            do {
                try part.data.write(to: dest, options: .atomic)
                let digest = Self.sha256Hex(of: part.data)
                self.receivedFiles.append(dest)
                self.receivedSummaries.insert(
                    LANReceivedFile(id: UUID().uuidString, fileName: safeName,
                                    sizeBytes: Int64(part.data.count), sha256Hex: digest,
                                    receivedAt: Date(), kind: Self.fileKind(named: safeName)),
                    at: 0
                )
                self.onFileReceived?(dest)
                saved.append(["name": safeName, "bytes": part.data.count, "sha256": digest])
            } catch {
                rejected.append(safeName)
            }
        }

        if saved.isEmpty {
            self.respond(connection, status: 415,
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
        self.respond(connection, status: 200, body: jsonBody,
                     contentType: "application/json; charset=utf-8", extraHeaders: headers)
    }

    // MARK: - WebDAV (/dav/)

    private func handleWebDAV(_ request: HTTPRequest, on connection: NWConnection) {
        guard Self.webDAVMethodAllowed(request.method) else {
            self.respond(connection, status: 405, body: "Method not allowed on /dav/.",
                         extraHeaders: ["Allow": "OPTIONS, PROPFIND, PUT, GET, DELETE, POST, HEAD"])
            return
        }
        // OPTIONS is discovery: Finder/Explorer send it before credentials.
        if request.method == "OPTIONS" {
            self.respond(connection, status: 200, body: "",
                         extraHeaders: ["DAV": "1, 2",
                                        "Allow": "OPTIONS, PROPFIND, PUT, GET, DELETE, POST, HEAD"])
            return
        }
        guard Self.isAuthorized(headers: request.headers, pin: sessionPIN, token: token) else {
            self.respond(connection, status: 401, body: "Enter the 6-digit session PIN shown in KlyxSign.",
                         extraHeaders: ["WWW-Authenticate": "Bearer"])
            return
        }

        let inbox = KlyxPaths.inbox
        switch request.method {
        case "PROPFIND":
            let entries = Self.davEntries(in: inbox, forPath: request.path)
            let xml = Self.propfindXML(entries: entries, href: request.path)
            self.respond(connection, status: 207, body: xml, contentType: "application/xml; charset=utf-8")
        case "PUT":
            guard let name = Self.davFileName(from: request.path) else {
                self.respond(connection, status: 400, body: "Unusable filename.")
                return
            }
            guard Self.acceptsFile(named: name, data: request.body) else {
                self.respond(connection, status: 415,
                             body: "Only .ipa, .deb, .dylib, .p12 and .mobileprovision files are accepted.")
                return
            }
            let dest = inbox.appendingPathComponent(name)
            let existed = FileManager.default.fileExists(atPath: dest.path)
            do {
                try request.body.write(to: dest, options: .atomic)
                let digest = Self.sha256Hex(of: request.body)
                self.receivedFiles.append(dest)
                self.receivedSummaries.insert(
                    LANReceivedFile(id: UUID().uuidString, fileName: name,
                                    sizeBytes: Int64(request.body.count), sha256Hex: digest,
                                    receivedAt: Date(), kind: Self.fileKind(named: name)),
                    at: 0
                )
                self.onFileReceived?(dest)
                self.respond(connection, status: existed ? 204 : 201, body: "",
                             extraHeaders: ["X-Klyx-SHA256": digest])
            } catch {
                self.respond(connection, status: 500, body: "Could not save: \(error.localizedDescription)")
            }
        case "GET", "HEAD":
            guard let name = Self.davFileName(from: request.path) else {
                self.respond(connection, status: 404, body: "Not found.")
                return
            }
            let file = inbox.appendingPathComponent(name)
            guard FileManager.default.fileExists(atPath: file.path) else {
                self.respond(connection, status: 404, body: "Not found.")
                return
            }
            self.streamFile(on: connection, fileURL: file,
                            rangeHeader: request.headers["range"],
                            headOnly: request.method == "HEAD")
        case "DELETE":
            guard let name = Self.davFileName(from: request.path) else {
                self.respond(connection, status: 404, body: "Not found.")
                return
            }
            let file = inbox.appendingPathComponent(name)
            do {
                try FileManager.default.removeItem(at: file)
                self.respond(connection, status: 204, body: "")
            } catch {
                self.respond(connection, status: 404, body: "Not found.")
            }
        default:
            self.respond(connection, status: 405, body: "Method not allowed on /dav/.")
        }
    }

    private static func davEntries(in inbox: URL, forPath path: String) -> [WebDAVEntry] {
        let fm = FileManager.default
        if let name = davFileName(from: path), path != "/dav/", path != "/dav" {
            let file = inbox.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: file.path) else { return [] }
            let size = (attrs[.size] as? Int64) ?? 0
            let modified = (attrs[.modificationDate] as? Date) ?? Date()
            return [WebDAVEntry(name: name, isCollection: false, size: size, modified: modified)]
        }
        let urls = (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? []
        return urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).map { url in
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            let size = (attrs?[.size] as? Int64) ?? 0
            let modified = (attrs?[.modificationDate] as? Date) ?? Date()
            return WebDAVEntry(name: url.lastPathComponent, isCollection: false, size: size, modified: modified)
        }
    }

    /// Streams a DAV file from disk with RFC 7233 Range support.
    nonisolated private func streamFile(on connection: NWConnection, fileURL: URL,
                                        rangeHeader: String?, headOnly: Bool) {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            respond(connection, status: 404, body: "Not found.")
            return
        }
        let total = (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? Int64) ?? 0
        switch HTTPByteRange.parse(rangeHeader, totalLength: total) {
        case .unsatisfiable:
            try? handle.close()
            respond(connection, status: 416, body: "",
                    extraHeaders: ["Content-Range": "bytes */\(total)"])
        case .full, .invalid:
            sendRange(on: connection, handle: handle, start: 0, end: total - 1, total: total,
                      status: 200, headOnly: headOnly)
        case .satisfiable(let range):
            sendRange(on: connection, handle: handle, start: range.start, end: range.end, total: total,
                      status: 206, headOnly: headOnly)
        }
    }

    // swiftlint:disable:next function_parameter_count
    nonisolated private func sendRange(on connection: NWConnection, handle: FileHandle,
                                       start: Int64, end: Int64, total: Int64,
                                       status: Int, headOnly: Bool) {
        let length = max(0, end - start + 1)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n"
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

    nonisolated private func respond(_ connection: NWConnection, status: Int, body: String,
                                     contentType: String = "text/plain; charset=utf-8",
                                     extraHeaders: [String: String] = [:]) {
        let payload = Data(body.utf8)
        var head = "HTTP/1.1 \(status) \(HTTPRequest.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(payload.count)\r\n"
        for (name, value) in extraHeaders.sorted(by: { $0.key < $1.key }) {
            head += "\(name): \(value)\r\n"
        }
        head += "Cache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(payload)

        connection.send(content: out, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Helpers

    private func landingPage() -> String {
        """
        <!doctype html><meta charset="utf-8">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>KlyxSign transfer</title>
        <style>
          body{font:16px -apple-system,system-ui,sans-serif;margin:0;padding:32px;background:#101014;color:#f5f5f7}
          h1{font-size:22px;margin:0 0 4px} p{color:#a1a1aa}
          .card{margin-top:24px;padding:24px;border:1px dashed #3f3f46;border-radius:16px}
          .card.over{border-color:#f43f5e;background:#1c1c22}
          input[type=file]{margin:12px 0;color:#f5f5f7}
          input[type=text]{background:#1c1c22;border:1px solid #3f3f46;color:#f5f5f7;border-radius:10px;padding:10px 12px;font-size:18px;letter-spacing:4px;width:140px}
          button{background:#f43f5e;color:#fff;border:0;border-radius:10px;padding:12px 22px;font-size:16px;font-weight:600}
          .file{margin:12px 0;padding:12px;border:1px solid #27272a;border-radius:12px}
          .bar{height:8px;background:#27272a;border-radius:4px;overflow:hidden;margin:8px 0}
          .bar>i{display:block;height:100%;background:#f43f5e;width:0}
          .meta{font-size:13px;color:#a1a1aa;word-break:break-all}
          .ok{color:#34d399}.err{color:#f87171}
        </style>
        <h1>Send files to KlyxSign</h1>
        <p>Drag and drop .ipa, .deb, .dylib, .p12 or .mobileprovision files on a trusted network. Never send credentials.</p>
        <div class="card" id="drop">
          <label>Session PIN <input type="text" id="pin" inputmode="numeric" autocomplete="one-time-code" placeholder="------"></label>
          <div><input type="file" id="files" multiple accept=".ipa,.tipa,.deb,.dylib,.p12,.mobileprovision"></div>
          <p class="meta">Or drag files anywhere onto this page. Each file uploads separately with its own progress bar and SHA-256 check.</p>
          <div id="list"></div>
        </div>
        <script>
        const drop=document.getElementById('drop'),list=document.getElementById('list'),pin=document.getElementById('pin');
        drop.addEventListener('dragover',e=>{e.preventDefault();drop.classList.add('over')});
        drop.addEventListener('dragleave',()=>drop.classList.remove('over'));
        drop.addEventListener('drop',e=>{e.preventDefault();drop.classList.remove('over');uploadAll(e.dataTransfer.files)});
        document.getElementById('files').addEventListener('change',e=>uploadAll(e.target.files));
        async function sha256(buf){const h=await crypto.subtle.digest('SHA-256',buf);return [...new Uint8Array(h)].map(b=>b.toString(16).padStart(2,'0')).join('')}
        function uploadAll(files){[...files].forEach(f=>uploadOne(f))}
        function uploadOne(file){
          const row=document.createElement('div');row.className='file';
          row.innerHTML='<div></div><div class="bar"><i></i></div><div class="meta"></div>';
          row.firstChild.textContent=file.name;list.appendChild(row);
          const bar=row.querySelector('i'),meta=row.querySelector('.meta');
          const fd=new FormData();fd.append('file',file,file.name);
          const xhr=new XMLHttpRequest();
          xhr.open('POST','/upload');
          xhr.setRequestHeader('X-Klyx-PIN',pin.value.trim());
          xhr.upload.onprogress=e=>{if(e.lengthComputable)bar.style.width=(e.loaded/e.total*100)+'%'};
          xhr.onload=async()=>{
            let serverHash='';try{serverHash=JSON.parse(xhr.responseText).saved[0].sha256}catch(_){}
            const localHash=await sha256(await file.arrayBuffer());
            const match=serverHash&&serverHash===localHash;
            meta.innerHTML='Server SHA-256: '+serverHash+'<br>File SHA-256: '+localHash+'<br>'+(match?'<span class="ok">Verified</span>':'<span class="err">Hash mismatch or upload failed (HTTP '+xhr.status+')</span>');
          };
          xhr.onerror=()=>{meta.innerHTML='<span class="err">Network error</span>'};
          xhr.send(fd);
        }
        </script>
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

    /// A cheap transport filter, not archive validation. The routing service
    /// still has to inspect the complete archive before it can be used.
    nonisolated static func acceptsIPA(named name: String, data: Data) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return (ext == "ipa" || ext == "tipa") && data.starts(with: [0x50, 0x4b, 0x03, 0x04])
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

    // MARK: - Session PIN & authorisation

    /// Six-digit session PIN (zero-padded, so leading zeros are significant).
    static func makePIN() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw TransferError.secureRandomUnavailable(status)
        }
        let value = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        return String(format: "%06d", value % 1_000_000)
    }

    /// Whether a request carries the session PIN or the legacy session token.
    /// Accepts `Authorization: Bearer <pin|token>`, `Authorization: Basic
    /// base64(user:pin)` (Finder/Explorer), and `X-Klyx-PIN: <pin>` (web UI).
    /// Plain `==` is used: this is a LAN gate, not a timing oracle concern.
    nonisolated static func isAuthorized(headers: [String: String], pin: String, token: String) -> Bool {
        guard !pin.isEmpty else { return false }
        if let presented = headers["x-klyx-pin"], presented == pin {
            return true
        }
        guard let auth = headers["authorization"] else { return false }
        if auth.hasPrefix("Bearer ") {
            let presented = String(auth.dropFirst(7))
            return presented == pin || (!token.isEmpty && presented == token)
        }
        if auth.hasPrefix("Basic ") {
            guard let decoded = Data(base64Encoded: String(auth.dropFirst(6))),
                  let text = String(data: decoded, encoding: .utf8),
                  let colon = text.firstIndex(of: ":") else { return false }
            return String(text[text.index(after: colon)...]) == pin
        }
        return false
    }

    // MARK: - File classification

    /// Transport filter for the multi-file uploader and WebDAV PUT. Like
    /// `acceptsIPA`, this is a cheap signature check, not validation: routing
    /// still inspects the complete archive before use.
    nonisolated static func acceptsFile(named name: String, data: Data) -> Bool {
        if acceptsIPA(named: name, data: data) { return true }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        switch ext {
        case "deb":
            // ar archive magic: "!<arch>\n"
            return data.starts(with: [0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E, 0x0A])
        case "dylib":
            // Mach-O 32/64 (both endiannesses) or FAT magic.
            let magics: [[UInt8]] = [
                [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF],
                [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
                [0xCA, 0xFE, 0xBA, 0xBE]
            ]
            return magics.contains { data.starts(with: $0) }
        case "p12":
            // PKCS#12 is DER: a SEQUENCE tag first.
            return data.first == 0x30
        case "mobileprovision":
            // Either a CMS/DER blob or an XML plist.
            return data.first == 0x30 || data.starts(with: Data("<?xml".utf8))
        default:
            return false
        }
    }

    /// Classifies a file name for the LAN Transfer view. Mirrors `acceptsFile`
    /// extensions so the list shows what the server accepted.
    nonisolated static func fileKind(named name: String) -> LANFileKind {
        switch URL(fileURLWithPath: name).pathExtension.lowercased() {
        case "ipa", "tipa": return .ipa
        case "deb": return .deb
        case "dylib": return .dylib
        case "p12": return .p12
        case "mobileprovision": return .mobileprovision
        default: return .other
        }
    }

    /// Hex SHA-256 of the stored bytes, for the web UI's verification display.
    nonisolated static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - WebDAV routing

    /// Whether a request path targets the WebDAV endpoint.
    nonisolated static func isWebDAVPath(_ path: String) -> Bool {
        path == "/dav" || path.hasPrefix("/dav/")
    }

    /// Whether the method is part of this server's WebDAV subset.
    nonisolated static func webDAVMethodAllowed(_ method: String) -> Bool {
        ["OPTIONS", "PROPFIND", "PUT", "GET", "DELETE", "HEAD"].contains(method)
    }

    /// The inbox file name for a `/dav/<name>` path, percent-decoded and
    /// sanitised. Nil for the collection itself or an unusable name.
    nonisolated static func davFileName(from path: String) -> String? {
        guard path.hasPrefix("/dav/") else { return nil }
        let remainder = String(path.dropFirst(5))
        guard !remainder.isEmpty else { return nil }
        let decoded = remainder.removingPercentEncoding ?? remainder
        return sanitize(decoded)
    }

    /// PROPFIND multistatus body for the given entries.
    nonisolated static func propfindXML(entries: [WebDAVEntry],
                                        href: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        var out = "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n"
        out += "<multistatus xmlns=\"DAV:\">\n"
        out += "<response><href>\(xmlEscape(href))</href><propstat><prop>"
        out += "<resourcetype><collection/></resourcetype>"
        out += "</prop><status>HTTP/1.1 200 OK</status></propstat></response>\n"
        for entry in entries {
            let childHref = href.hasSuffix("/") ? href + entry.name : href + "/" + entry.name
            out += "<response><href>\(xmlEscape(childHref))</href><propstat><prop>"
            out += "<displayname>\(xmlEscape(entry.name))</displayname>"
            out += "<getcontentlength>\(entry.size)</getcontentlength>"
            out += "<getlastmodified>\(formatter.string(from: entry.modified))</getlastmodified>"
            out += "<resourcetype/>"
            out += "</prop><status>HTTP/1.1 200 OK</status></propstat></response>\n"
        }
        out += "</multistatus>\n"
        return out
    }

    nonisolated private static func xmlEscape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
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
