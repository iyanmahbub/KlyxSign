//
//  LocalTransferService.swift
//  KlyxSign
//
//  UI-facing `@MainActor` facade over `actor LocalTransferServer` (the
//  Network.framework HTTP + WebDAV listener for drag-and-drop from a Mac/PC browser).
//

import CryptoKit
import Foundation
import KlyxShared
import Security

@MainActor
final class LocalTransferService: ObservableObject {
    static let shared = LocalTransferService()
    static let bonjourServiceType = "_http._tcp"

    struct WebDAVEntry: Sendable {
        var name: String
        var isCollection: Bool
        var size: Int64
        var modified: Date
    }

    enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(port: UInt16, token: String)
        case failed(String)
    }

    static let maxRequestBytes = 256 * 1024 * 1024
    static let maxHeaderBytes = 32 * 1024

    @Published private(set) var state: State = .stopped
    @Published private(set) var receivedFiles: [URL] = []
    /// Structured records for the LAN Transfer view, newest first.
    @Published private(set) var receivedSummaries: [LANReceivedFile] = []

    /// Session token; embedded in the upload URL so a stray scanner cannot post.
    private(set) var token: String = ""
    /// Six-digit session PIN. Shown on the device; authorises uploads and
    /// WebDAV writes from browsers and Finder/Explorer mounts.
    private(set) var sessionPIN: String = ""

    /// Called on the main actor for every accepted file.
    var onFileReceived: ((URL) -> Void)?

    private lazy var server: LocalTransferServer = {
        LocalTransferServer(
            onStateChange: { [weak self] newState, newToken, newPIN in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.token = newToken
                    self.sessionPIN = newPIN
                    self.state = newState
                }
            },
            onFileAccepted: { [weak self] url, summary in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.receivedFiles.append(url)
                    self.receivedSummaries.insert(summary, at: 0)
                    self.onFileReceived?(url)
                }
            }
        )
    }()

    private init() {}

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
        state = .starting
        let snapshot = await server.start(bonjourServiceType: Self.bonjourServiceType)
        token = snapshot.token
        sessionPIN = snapshot.pin
        state = snapshot.state
    }

    func stop() {
        token = ""
        sessionPIN = ""
        state = .stopped
        let currentServer = server
        Task { await currentServer.stop() }
    }

    // MARK: - Helpers & Pure Parsing / Policy

    nonisolated static func landingPageHTML() -> String {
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

    nonisolated static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw TransferError.secureRandomUnavailable(status)
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func acceptsIPA(named name: String, data: Data) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return (ext == "ipa" || ext == "tipa") && data.starts(with: [0x50, 0x4b, 0x03, 0x04])
    }

    nonisolated static func sanitize(_ name: String) -> String? {
        let base = URL(fileURLWithPath: name).lastPathComponent
        guard !base.isEmpty, base != ".", base != "..", !base.contains("/") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._- ")
        guard base.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return base
    }

    nonisolated static func isIPAddress(_ host: String) -> Bool {
        host.split(separator: ".").count == 4
            && host.split(separator: ".").allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    nonisolated static func makePIN() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 4)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            throw TransferError.secureRandomUnavailable(status)
        }
        let value = UInt32(bytes[0]) << 24 | UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])
        return String(format: "%06d", value % 1_000_000)
    }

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

    nonisolated static func acceptsFile(named name: String, data: Data) -> Bool {
        if acceptsIPA(named: name, data: data) { return true }
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        switch ext {
        case "deb":
            return data.starts(with: [0x21, 0x3C, 0x61, 0x72, 0x63, 0x68, 0x3E, 0x0A])
        case "dylib":
            let magics: [[UInt8]] = [
                [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF],
                [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
                [0xCA, 0xFE, 0xBA, 0xBE]
            ]
            return magics.contains { data.starts(with: $0) }
        case "p12":
            return data.first == 0x30
        case "mobileprovision":
            return data.first == 0x30 || data.starts(with: Data("<?xml".utf8))
        default:
            return false
        }
    }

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

    nonisolated static func sha256Hex(of data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func isWebDAVPath(_ path: String) -> Bool {
        path == "/dav" || path.hasPrefix("/dav/")
    }

    nonisolated static func webDAVMethodAllowed(_ method: String) -> Bool {
        ["OPTIONS", "PROPFIND", "PUT", "GET", "DELETE", "HEAD"].contains(method)
    }

    nonisolated static func davFileName(from path: String) -> String? {
        guard path.hasPrefix("/dav/") else { return nil }
        let remainder = String(path.dropFirst(5))
        guard !remainder.isEmpty else { return nil }
        let decoded = remainder.removingPercentEncoding ?? remainder
        return sanitize(decoded)
    }

    nonisolated static func propfindXML(entries: [WebDAVEntry], href: String) -> String {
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
