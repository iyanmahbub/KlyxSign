import Foundation
import KlyxShared
import Security
import SwiftUI
import UIKit

enum Crypto {
    static func sha256(_ d: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        d.withUnsafeBytes { sayo_sha256($0.baseAddress, d.count, &out) }
        return Data(out)
    }

    static func hmac(_ key: Data, _ msg: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        key.withUnsafeBytes { k in
            msg.withUnsafeBytes { m in
                sayo_hmac_sha256(k.bindMemory(to: UInt8.self).baseAddress, key.count, m.bindMemory(to: UInt8.self).baseAddress, msg.count, &out)
            }
        }
        return Data(out)
    }

    static func pbkdf2(_ pw: Data, salt: Data, iterations: Int) -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        pw.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                sayo_pbkdf2_sha256(p.bindMemory(to: UInt8.self).baseAddress, pw.count, s.bindMemory(to: UInt8.self).baseAddress, salt.count, UInt32(iterations), &out, 32)
            }
        }
        return Data(out)
    }

    static func cbcDecrypt(key: Data, iv: Data, _ data: Data) throws -> Data {
        var out = sayo_buf()
        let ivb = [UInt8](iv.prefix(16))
        let rc = key.withUnsafeBytes { k in
            data.withUnsafeBytes { d in
                sayo_aes_cbc_decrypt(k.bindMemory(to: UInt8.self).baseAddress, key.count, ivb, d.bindMemory(to: UInt8.self).baseAddress, data.count, &out)
            }
        }
        defer { sayo_buf_free(&out) }
        guard rc == 0, let p = out.data else { throw SayoError.last("Decryption failed") }
        return Data(bytes: p, count: out.len)
    }

    static func gcmDecrypt(key: Data, _ blob: Data) throws -> Data {
        guard blob.count > 3 + 16 + 16 else { throw SayoError("Encrypted token is too short") }
        let b = [UInt8](blob)
        let aad = Array(b[0..<3])
        let iv = Array(b[3..<19])
        let tag = Array(b[(b.count - 16)...])
        let ct = Array(b[19..<(b.count - 16)])
        var out = sayo_buf()
        let rc = key.withUnsafeBytes { k in
            sayo_aes_gcm_decrypt(k.bindMemory(to: UInt8.self).baseAddress, key.count, iv, 16, aad, 3, ct, ct.count, tag, &out)
        }
        defer { sayo_buf_free(&out) }
        guard rc == 0, let p = out.data else { throw SayoError.last("Token decryption failed") }
        return Data(bytes: p, count: out.len)
    }

    static func random(_ n: Int) -> Data {
        var d = Data(count: n)
        _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
        return d
    }
}

/// Anisette client: the v3 protocol (provisioning over WebSocket + /v3/get_headers) with a
/// v1 fallback (GET / returning JSON). Since October 2026 Apple rejects anisette that does not
/// match the client info it was made for, so every Apple request uses the client info and the
/// user agent that the anisette server reports at /v3/client_info.
final class Anisette {
    /// Mac-based servers: Apple accepts these. Android-based ones fail with -80045 or HTTP 401.
    static let presets: [(name: String, url: String)] = [
        ("iloader", "https://ani.iloader.app"),
        ("jkcoxson (Mac)", "https://mac-ani.jkcoxson.com"),
        ("SideStore (new)", "https://new.ani.sidestore.io"),
    ]
    static let defaultServer = "https://ani.iloader.app"
    /// Servers that Apple now rejects; settings pointing here are migrated to the default.
    static let rejectedServers: Set<String> = ["https://ani.sidestore.io", "https://ani.sidestore.zip",
                                               "http://ani.sidestore.io", "https://ani.sidestore.io/"]
    static let xcodeVersion = "27.0 (27A5218g)"
    static let lookupURL = URL(string: "https://gsa.apple.com/grandslam/GsService2/lookup")!

    let server: String
    private(set) var version = "v3"
    private(set) var clientInfo = ""
    private(set) var userAgent = ""
    private(set) var headers: [String: String] = [:]
    private(set) var bag: [String: String] = [:]
    private var fetchedAt = Date.distantPast
    private var identifier: Data
    private var adiPB: Data?

    init(server raw: String) {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if !s.isEmpty && !s.contains("://") { s = "https://" + s }
        server = s
        identifier = Crypto.random(16)
        loadState()
    }

    static func fetch(_ server: String) async throws -> Anisette {
        let explicit = server.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = await MainActor.run { () -> (candidates: [AnisetteEndpointCandidate], settingsURL: String, onDeviceSupported: Bool) in
            let settingsURL = AppState.shared.settings.anisetteURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = AppState.shared.anisetteSourcePort else {
                return ([], settingsURL, false)
            }
            return (port.fallbackChain(for: port.currentSource), settingsURL, port.isOnDeviceSupported)
        }

        var ordered: [AnisetteEndpointCandidate] = []
        if !explicit.isEmpty, explicit != resolved.settingsURL,
           let pinned = AnisetteSourceService.normalizeCommunityURL(explicit) {
            ordered.append(.communityServer(pinned))
        }
        for candidate in resolved.candidates where !ordered.contains(candidate) {
            ordered.append(candidate)
        }
        if ordered.isEmpty {
            let fallback = explicit.isEmpty ? defaultServer : explicit
            guard let url = AnisetteSourceService.normalizeCommunityURL(fallback) else {
                throw SayoError(L("Invalid anisette server"))
            }
            ordered.append(.communityServer(url))
        }

        var lastError: Error?
        for candidate in ordered {
            switch candidate {
            case .communityServer(let url), .localAltServer(let url):
                do {
                    let instance = Anisette(server: url.absoluteString)
                    try await instance.detect()
                    try await instance.loadBag()
                    try await instance.refresh()
                    return instance
                } catch {
                    lastError = error
                }
            case .onDevice:
                if !resolved.onDeviceSupported {
                    lastError = lastError ?? SayoError(L("On-device anisette data is not supported on stock iOS builds. Choose Automatic, a Community Server, or Local AltServer."))
                }
            }
        }
        throw lastError ?? SayoError(L("Invalid anisette server"))
    }

    // MARK: identity (persisted per server so we provision only once)

    private var stateKey: String { "anisette.v3." + Crypto.sha256(Data(server.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined() }

    private func loadState() {
        guard let s = Keychain.get(stateKey), let d = s.data(using: .utf8),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: String],
              let id = o["identifier"].flatMap({ Data(base64Encoded: $0) }), id.count == 16 else { return }
        identifier = id
        adiPB = o["adi_pb"].flatMap { Data(base64Encoded: $0) }
    }

    private func saveState() {
        var o = ["identifier": identifier.base64EncodedString()]
        if let p = adiPB { o["adi_pb"] = p.base64EncodedString() }
        if let d = try? JSONSerialization.data(withJSONObject: o), let s = String(data: d, encoding: .utf8) {
            Keychain.set(s, for: stateKey)
        }
    }

    func reset() {
        identifier = Crypto.random(16)
        adiPB = nil
        fetchedAt = .distantPast
        saveState()
    }

    var deviceID: String {
        let b = [UInt8](identifier)
        return UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])).uuidString.lowercased()
    }
    var localUserID: String { Crypto.sha256(identifier).map { String(format: "%02x", $0) }.joined() }
    var isProvisioned: Bool { version == "v1" || adiPB != nil }
    var isMacClient: Bool { clientInfo.contains("Mac OS X") || clientInfo.contains("macOS") }
    var isLegacyClient: Bool { clientInfo.contains("3594.4.19") }

    // MARK: discovery

    private func getJSON(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 20) async throws -> [String: Any] {
        guard let url = URL(string: server + path) else { throw SayoError(L("Invalid anisette server")) }
        var r = URLRequest(url: url)
        r.timeoutInterval = timeout
        if let b = body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: b)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await URLSession.shared.data(for: r)
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SayoError(L("This is not an anisette server, or it is down."))
        }
        return o
    }

    func detect() async throws {
        if let url = URL(string: server + "/v3/client_info") {
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue(AnisetteClientInfo.defaultUserAgent, forHTTPHeaderField: "User-Agent")
            if let (data, resp) = try? await URLSession.shared.data(for: request),
               let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
               let parsed = AnisetteSourceService.parseClientInfo(from: data) {
                let aligned = AnisetteSourceService.alignedHeaders(from: parsed)
                version = parsed.protocolVersion.isEmpty ? "v3" : parsed.protocolVersion
                clientInfo = aligned.clientInfo
                userAgent = aligned.userAgent
                return
            }
        }
        let o = try await getJSON("/")
        guard o["X-Apple-I-MD"] != nil, o["X-Apple-I-MD-M"] != nil else {
            throw SayoError(L("The anisette server response is missing machine data"))
        }
        version = "v1"
        let rawClientInfo = (o["X-MMe-Client-Info"] as? String) ?? AnisetteClientInfo.defaultClientInfo
        let aligned = AnisetteSourceService.alignedHeaders(from: AnisetteClientInfo(
            protocolVersion: "v1",
            clientInfo: rawClientInfo,
            userAgent: ""
        ))
        clientInfo = aligned.clientInfo
        userAgent = aligned.userAgent
    }

    // MARK: Apple

    func applyBase(_ r: inout URLRequest, json: Bool = false) {
        let ct = json ? "application/json" : "text/x-xml-plist"
        let aligned = AnisetteSourceService.alignedHeaders(
            from: clientInfo.isEmpty ? nil : AnisetteClientInfo(
                protocolVersion: version,
                clientInfo: clientInfo,
                userAgent: userAgent
            )
        )
        r.setValue(ct, forHTTPHeaderField: "Content-Type")
        r.setValue(ct, forHTTPHeaderField: "Accept")
        r.setValue(aligned.clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
        r.setValue(aligned.userAgent, forHTTPHeaderField: "User-Agent")
        r.setValue(Anisette.xcodeVersion, forHTTPHeaderField: "X-Xcode-Version")
        r.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
    }

    func loadBag() async throws {
        var r = URLRequest(url: Anisette.lookupURL)
        applyBase(&r)
        let (data, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, h.statusCode == 401 {
            throw SayoError(L("Apple rejected this anisette server. Choose a Mac-based server like ani.iloader.app."))
        }
        guard let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let urls = p["urls"] as? [String: Any] else { throw SayoError(L("Unexpected response from Apple")) }
        bag = urls.compactMapValues { $0 as? String }
    }

    func url(_ key: String) throws -> URL {
        guard let s = bag[key], let u = URL(string: s) else { throw SayoError(L("Unexpected response from Apple") + " (\(key))") }
        return u
    }

    private func applePlist(_ url: URL, _ request: [String: Any]) async throws -> [String: Any] {
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        applyBase(&r)
        r.setValue(localUserID, forHTTPHeaderField: "X-Apple-I-MD-LU")
        r.setValue(deviceID, forHTTPHeaderField: "X-Mme-Device-Id")
        r.setValue(Anisette.clientTime(), forHTTPHeaderField: "X-Apple-I-Client-Time")
        r.setValue("UTC", forHTTPHeaderField: "X-Apple-I-TimeZone")
        r.setValue("en_US", forHTTPHeaderField: "X-Apple-Locale")
        r.httpBody = try PropertyListSerialization.data(fromPropertyList: ["Header": [String: Any](), "Request": request], format: .xml, options: 0)
        let (data, resp) = try await URLSession.shared.data(for: r)
        if let h = resp as? HTTPURLResponse, h.statusCode == 401 {
            throw SayoError(L("Apple rejected this anisette server. Choose a Mac-based server like ani.iloader.app."))
        }
        guard let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let out = p["Response"] as? [String: Any] else { throw SayoError(L("Unexpected response from Apple")) }
        return out
    }

    // MARK: v3 provisioning

    private func provision() async throws {
        let start = try url("midStartProvisioning"), finish = try url("midFinishProvisioning")
        let wsString = server.replacingOccurrences(of: "https://", with: "wss://").replacingOccurrences(of: "http://", with: "ws://")
        guard let wsURL = URL(string: wsString + "/v3/provisioning_session") else { throw SayoError(L("Invalid anisette server")) }
        let task = URLSession.shared.webSocketTask(with: wsURL)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        func send(_ o: [String: String]) async throws {
            let d = try JSONSerialization.data(withJSONObject: o)
            try await task.send(.string(String(data: d, encoding: .utf8) ?? "{}"))
        }
        for _ in 0..<12 {
            let msg = try await task.receive()
            let text: String
            switch msg {
            case .string(let s): text = s
            case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
            @unknown default: text = ""
            }
            guard let m = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] else { continue }
            switch m["result"] as? String ?? "" {
            case "GiveIdentifier":
                try await send(["identifier": identifier.base64EncodedString()])
            case "GiveStartProvisioningData":
                let r = try await applePlist(start, [:])
                guard let spim = r["spim"] as? String else { throw SayoError(L("Unexpected response from Apple")) }
                try await send(["spim": spim])
            case "GiveEndProvisioningData":
                let r = try await applePlist(finish, ["cpim": m["cpim"] as? String ?? ""])
                guard let ptm = r["ptm"] as? String, let tk = r["tk"] as? String else { throw SayoError(L("Unexpected response from Apple")) }
                try await send(["ptm": ptm, "tk": tk])
            case "ProvisioningSuccess":
                guard let s = m["adi_pb"] as? String, let d = Data(base64Encoded: s) else { throw SayoError(L("Anisette provisioning failed")) }
                adiPB = d
                saveState()
                return
            case let other:
                let detail = (m["message"] as? String).map { ": " + $0 } ?? ""
                throw SayoError(L("Anisette provisioning failed") + " (\(other)\(detail))")
            }
        }
        throw SayoError(L("Anisette provisioning failed"))
    }

    // MARK: headers

    static func clientTime() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: Date())
    }

    func refresh() async throws {
        var h: [String: String] = [:]
        if version == "v1" {
            let o = try await getJSON("/")
            for (k, v) in o { if let s = v as? String { h[k] = s } else if let n = v as? NSNumber { h[k] = n.stringValue } }
            h["X-Apple-I-MD-LU"] = h["X-Apple-I-MD-LU"] ?? localUserID
            h["X-Mme-Device-Id"] = h["X-Mme-Device-Id"] ?? deviceID
        } else {
            var got: [String: Any]?
            for attempt in 0..<2 {
                if adiPB == nil { try await provision() }
                let o = try await getJSON("/v3/get_headers", body: ["identifier": identifier.base64EncodedString(),
                                                                     "adi_pb": adiPB?.base64EncodedString() ?? ""])
                if o["result"] as? String == "Headers" { got = o; break }
                if attempt == 0 { reset(); continue }
                throw SayoError(L("Anisette server error") + ": " + (o["message"] as? String ?? ""))
            }
            guard let o = got else { throw SayoError(L("Anisette server error")) }
            h["X-Apple-I-MD"] = o["X-Apple-I-MD"] as? String
            h["X-Apple-I-MD-M"] = o["X-Apple-I-MD-M"] as? String
            h["X-Apple-I-MD-RINFO"] = (o["X-Apple-I-MD-RINFO"] as? String) ?? (o["X-Apple-I-MD-RINFO"] as? NSNumber)?.stringValue ?? "17106176"
            h["X-Apple-I-MD-LU"] = localUserID
            h["X-Mme-Device-Id"] = deviceID
        }
        guard h["X-Apple-I-MD"] != nil, h["X-Apple-I-MD-M"] != nil else {
            throw SayoError(L("The anisette server response is missing machine data"))
        }
        h["X-Apple-I-SRL-NO"] = "0"
        h["X-Apple-I-Client-Time"] = Anisette.clientTime()
        h["X-Apple-I-TimeZone"] = "UTC"
        h["X-Apple-Locale"] = "en_US"
        headers = h
        fetchedAt = Date()
    }

    /// One-time passwords live about a minute; refresh before a request if needed.
    func fresh() async throws {
        if Date().timeIntervalSince(fetchedAt) > 40 { try await refresh() }
    }

    private static let anisetteKeys = ["X-Apple-I-Client-Time", "X-Apple-I-MD", "X-Apple-I-MD-M", "X-Apple-I-MD-LU",
                                       "X-Apple-I-MD-RINFO", "X-Apple-I-SRL-NO", "X-Apple-I-TimeZone", "X-Apple-Locale", "X-Mme-Device-Id"]

    var cpd: [String: Any] {
        var d: [String: Any] = ["bootstrap": true, "icscrec": true, "pbe": false, "prkgen": true, "svct": "iCloud", "loc": "en_US"]
        for k in Anisette.anisetteKeys { if let v = headers[k] { d[k] = v } }
        return d
    }

    /// Base headers plus the anisette headers, for 2FA and developer requests.
    func apply(_ r: inout URLRequest, json: Bool = false) {
        applyBase(&r, json: json)
        for k in Anisette.anisetteKeys { if let v = headers[k] { r.setValue(v, forHTTPHeaderField: k) } }
        r.setValue("en_US", forHTTPHeaderField: "Loc")
    }
}

/// Apple answers with a plist (sometimes a bare <dict>), JSON, an HTML page, nothing at all,
/// or a gzip body without Content-Encoding, depending on the endpoint. Same rules as the desktop.
enum AppleHTTP {
    static func send(_ r: URLRequest) async throws -> (Int, Data) {
        let (data, resp) = try await URLSession.shared.data(for: r)
        return ((resp as? HTTPURLResponse)?.statusCode ?? 0, gunzipIfNeeded(data))
    }

    static func parse(_ data: Data, status: Int, where place: String) throws -> [String: Any] {
        let body = gunzipIfNeeded(data)
        if body.allSatisfy({ $0 == 0x20 || $0 == 0x0a || $0 == 0x0d || $0 == 0x09 }) { return [:] }
        if let p = try? PropertyListSerialization.propertyList(from: GSAuth.plistBody(body), format: nil) {
            return (p as? [String: Any]) ?? ["value": p]
        }
        if let j = try? JSONSerialization.jsonObject(with: body) {
            return (j as? [String: Any]) ?? ["value": j]
        }
        let snippet = String(decoding: body.prefix(160), as: UTF8.self)
            .replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        throw SayoError(L("Unexpected response from Apple") + " (\(place), HTTP \(status)): " + snippet)
    }

    static func gunzipIfNeeded(_ d: Data) -> Data {
        let b = [UInt8](d.prefix(10))
        guard b.count == 10, b[0] == 0x1f, b[1] == 0x8b, b[2] == 8 else { return d }
        let flags = b[3]
        var i = 10
        let all = [UInt8](d)
        if flags & 4 != 0, all.count > i + 1 { i += 2 + (Int(all[i]) | (Int(all[i + 1]) << 8)) }
        if flags & 8 != 0 { while i < all.count && all[i] != 0 { i += 1 }; i += 1 }
        if flags & 16 != 0 { while i < all.count && all[i] != 0 { i += 1 }; i += 1 }
        if flags & 2 != 0 { i += 2 }
        guard i < all.count - 8 else { return d }
        let deflated = Data(all[i..<(all.count - 8)])
        return (try? (deflated as NSData).decompressed(using: .zlib) as Data) ?? d
    }
}

/// Friendly text for common GrandSlam error codes.
func grandSlamError(_ status: [String: Any]) -> SayoError? {
    let ec = (status["ec"] as? Int) ?? 0
    if ec == 0 { return nil }
    let known: [Int: String] = [
        -20101: L("Wrong Apple ID or password"), -22406: L("Wrong Apple ID or password"),
        -20209: L("This Apple ID is locked. Unlock it at iforgot.apple.com"), -20751: L("This Apple ID is locked. Unlock it at iforgot.apple.com"),
        -80045: L("Apple rejected the anisette data. Choose a Mac-based anisette server and reset anisette."),
        -80046: L("Apple rejected the anisette data. Choose a Mac-based anisette server and reset anisette."),
        -45061: L("Anisette is not provisioned for this server. Reset anisette and try again."),
        -22410: L("Too many attempts. Wait a few minutes and try again."),
        -22411: L("Apple is limiting sign-ins right now. Try again later."),
        -21669: L("Wrong code"),
        -22421: L("Wrong code"),
    ]
    let msg = known[ec] ?? (status["em"] as? String) ?? L("Unexpected response from Apple")
    return SayoError("\(msg) (\(ec))")
}

struct AppleSession: Codable {
    var adsid: String
    var idmsToken: String
    var xcodeToken: String
    var expiry: Date
    var email: String
    /// The anisette server used at sign-in. Developer requests must keep using it,
    /// like the desktop does; older sessions have none and fall back to the setting.
    var anisette: String? = nil
}

enum SecondFactor: Equatable {
    case trustedDevice
    case sms
}

enum TwoFactorDiagnostics {
    static func isValidCode(_ code: String) -> Bool {
        let bytes = Array(code.utf8)
        return bytes.count == 6 && bytes.allSatisfy { (48...57).contains($0) }
    }

    static func invalidCodeMessage(for factor: SecondFactor) -> String {
        let channel = channelName(factor)
        return "Enter the six-digit code from the \(channel). The code must contain digits only."
    }

    static func responseFailure(status: Int, body: Data,
                                factor: SecondFactor, action: String) -> String {
        let channel = channelName(factor)
        let explanation: String
        switch status {
        case 0:
            explanation = "Apple returned no HTTP response. Check your internet connection and try again."
        case 400:
            explanation = "Apple rejected the request or code. Request a fresh code and check that all six digits were entered."
        case 401, 403:
            explanation = factor == .trustedDevice
                ? "Apple refused the trusted-device request. Check that the device is online; choose SMS fallback if it cannot receive the prompt."
                : "Apple refused the SMS request. Check the trusted phone number on your Apple ID, or retry with a trusted device."
        case 404:
            explanation = "Apple's verification endpoint was not available. Retry later or choose the other verification channel."
        case 429:
            explanation = "Apple is rate-limiting verification attempts. Wait before requesting another code."
        case 500...599:
            explanation = "Apple's verification service is temporarily unavailable. Try again later; do not repeatedly resend codes."
        default:
            explanation = status >= 400
                ? "Apple rejected the request. Check the account's trusted devices or phone number and retry."
                : "Apple returned an unexpected response. Request a fresh code and retry."
        }
        let diagnostic = serverCode(in: body).map { " Diagnostic code: \($0)." } ?? ""
        return "\(action) via \(channel) failed (HTTP \(status)). \(explanation)\(diagnostic)"
    }

    static func networkFailure(factor: SecondFactor, action: String, error: Error) -> String {
        let networkError = error as NSError
        let reason: String
        switch networkError.code {
        case NSURLErrorNotConnectedToInternet:
            reason = "The device is offline. Connect to the internet and retry."
        case NSURLErrorTimedOut:
            reason = "The request timed out. Check the connection before requesting another code."
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
            reason = "Apple's verification host could not be resolved. Check DNS or try again later."
        default:
            reason = "Check the internet connection and retry."
        }
        return "\(action) via \(channelName(factor)) could not reach Apple (\(networkError.domain) \(networkError.code)). \(reason)"
    }

    static func appleFailure(_ message: String, factor: SecondFactor, action: String) -> String {
        let retry = factor == .trustedDevice
            ? "Request a fresh trusted-device code or switch to SMS."
            : "Request a fresh SMS code or switch to a trusted device."
        return "\(action) via \(channelName(factor)) was rejected: \(message). \(retry)"
    }

    static func payloadFailure(_ body: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else { return nil }
        let response = (root["Response"] as? [String: Any]) ?? root
        let errorObject = response["error"]
        let hasError = (response["hasError"] as? Bool) == true ||
            (response["success"] as? Bool) == false ||
            (errorObject != nil && !(errorObject is NSNull))
        guard hasError else { return nil }
        if let code = serverCode(in: body) { return "Apple reported verification error \(code)." }
        return "Apple reported a verification error without a diagnostic code."
    }

    private static func channelName(_ factor: SecondFactor) -> String {
        switch factor {
        case .trustedDevice: return "trusted device"
        case .sms: return "SMS"
        }
    }

    private static func serverCode(in body: Data) -> String? {
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        let plist = try? PropertyListSerialization.propertyList(from: GSAuth.plistBody(body), format: nil) as? [String: Any]
        guard let root = json ?? plist else { return nil }
        let response = (root["Response"] as? [String: Any]) ?? root
        let status = (response["Status"] as? [String: Any]) ?? response
        let error = status["error"] as? [String: Any] ?? response["error"] as? [String: Any]
        for value in [status["ec"], status["code"], status["errorCode"], error?["code"], error?["errorCode"]] {
            if let number = value as? NSNumber { return number.stringValue }
            if let text = value as? String,
               !text.isEmpty, text.count <= 40,
               text.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-").contains($0) }) {
                return text
            }
        }
        return nil
    }
}

final class GSAuth {
    let anisette: Anisette
    let email: String
    let password: String

    init(anisette: Anisette, email: String, password: String) {
        self.anisette = anisette
        // Apple's SRP hashes the account name in lower case: "Name@gmail.com" gets -22406
        // (wrong password) even with the right password.
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.password = password
    }

    /// Apple's session data is a bare <dict>...</dict> without the XML/plist wrapper.
    static func plistBody(_ d: Data) -> Data {
        let t = String(decoding: d.prefix(64), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix("<dict") || t.hasPrefix("<array") else { return d }
        return Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\">".utf8) + d + Data("</plist>".utf8)
    }

    private func post(_ body: [String: Any]) async throws -> [String: Any] {
        try await anisette.fresh()
        var request = body
        request["cpd"] = anisette.cpd
        let wrapped: [String: Any] = ["Header": ["Version": "1.0.1"], "Request": request]
        var r = URLRequest(url: try anisette.url("gsService"))
        r.httpMethod = "POST"
        r.httpBody = try PropertyListSerialization.data(fromPropertyList: wrapped, format: .xml, options: 0)
        anisette.applyBase(&r)
        r.setValue("close", forHTTPHeaderField: "Connection")
        let (status, data) = try await AppleHTTP.send(r)
        if [500, 503].contains(status) {
            throw SayoError(L("Apple rejected the anisette data. Choose a Mac-based anisette server and reset anisette.") + " (HTTP \(status))")
        }
        let plist = try AppleHTTP.parse(data, status: status, where: "sign-in")
        let resp = (plist["Response"] as? [String: Any]) ?? plist
        if let st = resp["Status"] as? [String: Any], let err = grandSlamError(st) { throw err }
        return resp
    }

    struct LoginResult {
        var adsid: String
        var idmsToken: String
        var sk: Data
        var c: Data
        var needs2FA: SecondFactor?
    }

    func login() async throws -> LoginResult {
        var srp = sayo_srp()
        var A = Data()
        repeat {
            let rnd = [UInt8](Crypto.random(32))
            sayo_srp_init(&srp, rnd)
            A = withUnsafeBytes(of: srp.A) { Data($0) }
        } while A.first == 0
        let initResp = try await post(["A2k": A, "o": "init", "ps": ["s2k", "s2k_fo"], "u": email])
        guard let sp = initResp["sp"] as? String, let iter = initResp["i"] as? Int,
              let salt = initResp["s"] as? Data, let B = initResp["B"] as? Data, let c = initResp["c"] as? String else {
            throw SayoError(L("Apple did not accept the login request"))
        }
        let hashed = Crypto.sha256(Data(password.utf8))
        let pwInput = sp == "s2k_fo" ? Data(hashed.map { String(format: "%02x", $0) }.joined().utf8) : hashed
        let passKey = Crypto.pbkdf2(pwInput, salt: salt, iterations: iter)
        let rc = passKey.withUnsafeBytes { pk in
            salt.withUnsafeBytes { s in
                B.withUnsafeBytes { b in
                    sayo_srp_process(&srp, email, pk.bindMemory(to: UInt8.self).baseAddress, passKey.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     b.bindMemory(to: UInt8.self).baseAddress, B.count)
                }
            }
        }
        if rc != 0 { throw SayoError.last("SRP failed") }
        let M1 = withUnsafeBytes(of: srp.M1) { Data($0) }
        let M2 = withUnsafeBytes(of: srp.M2) { Data($0) }
        let K = withUnsafeBytes(of: srp.K) { Data($0) }
        let complete = try await post(["M1": M1, "c": c, "o": "complete", "u": email])
        if let serverM2 = complete["M2"] as? Data, serverM2 != M2 { throw SayoError(L("Apple server proof mismatch")) }
        guard let spd = complete["spd"] as? Data else { throw SayoError(L("Apple did not send session data")) }
        let key = Crypto.hmac(K, Data("extra data key:".utf8))
        let iv = Crypto.hmac(K, Data("extra data iv:".utf8)).prefix(16)
        let dec = try Crypto.cbcDecrypt(key: key, iv: Data(iv), spd)
        guard let sd = try PropertyListSerialization.propertyList(from: Self.plistBody(dec), format: nil) as? [String: Any],
              let adsid = sd["adsid"] as? String, let idms = sd["GsIdmsToken"] as? String,
              let sk = sd["sk"] as? Data, let cc = sd["c"] as? Data else {
            throw SayoError(L("Cannot read Apple session"))
        }
        var second: SecondFactor?
        if let st = complete["Status"] as? [String: Any], let au = st["au"] as? String {
            if au == "trustedDeviceSecondaryAuth" { second = .trustedDevice }
            else if au == "secondaryAuth" { second = .sms }
            else if au != "repair" { throw SayoError(L("Apple asks for an extra step. Finish it on appleid.apple.com and try again.") + " (\(au))") }
        }
        return LoginResult(adsid: adsid, idmsToken: idms, sk: sk, c: cc, needs2FA: second)
    }

    private func authRequest(_ url: URL, method: String, r: LoginResult, json: Bool = false) async throws -> URLRequest {
        try await anisette.fresh()
        // October 2026: Apple refuses auth traffic whose X-Mme-Client-Info does
        // not match the anisette machine data it was made for. Fail closed with
        // guidance instead of sending a request that will be refused blind.
        guard !anisette.clientInfo.isEmpty else {
            throw SayoError(GrandSlamAuthDiagnostics.missingClientInfoMessage)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        anisette.apply(&req, json: json)
        for (field, value) in GrandSlamTwoFactorProtocol.alignedHeaders(clientInfo: anisette.clientInfo,
                                                                        userAgent: anisette.userAgent) {
            req.setValue(value, forHTTPHeaderField: field)
        }
        let ident = Data("\(r.adsid):\(r.idmsToken)".utf8).base64EncodedString()
        req.setValue(ident, forHTTPHeaderField: "X-Apple-Identity-Token")
        return req
    }

    private func twoFactorTransport(_ request: URLRequest,
                                    factor: SecondFactor,
                                    action: String) async throws -> (Int, Data) {
        do {
            return try await AppleHTTP.send(request)
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: factor, action: action, error: error))
        }
    }

    private func evaluateTwoFactor(status: Int, data: Data,
                                   factor: SecondFactor, action: String) throws {
        guard (200..<300).contains(status) else {
            if GrandSlamAuthDiagnostics.isClientInfoRejection(status: status, body: data) {
                throw SayoError(GrandSlamAuthDiagnostics.clientInfoRejectionMessage(status: status))
            }
            throw SayoError(TwoFactorDiagnostics.responseFailure(status: status, body: data,
                                                                  factor: factor, action: action))
        }
        if let parsed = try? AppleHTTP.parse(data, status: status, where: "two-factor") {
            let response = (parsed["Response"] as? [String: Any]) ?? parsed
            let statusFields = (response["Status"] as? [String: Any]) ?? response
            if let error = grandSlamError(statusFields) {
                throw SayoError(TwoFactorDiagnostics.appleFailure(error.message, factor: factor, action: action))
            }
        }
        if let failure = TwoFactorDiagnostics.payloadFailure(data) {
            throw SayoError(TwoFactorDiagnostics.appleFailure(failure, factor: factor, action: action))
        }
    }

    private func sendTwoFactor(_ request: URLRequest,
                               factor: SecondFactor,
                               action: String) async throws -> (Int, Data) {
        let (status, data) = try await twoFactorTransport(request, factor: factor, action: action)
        try evaluateTwoFactor(status: status, data: data, factor: factor, action: action)
        return (status, data)
    }

    func requestCode(_ r: LoginResult, kind: SecondFactor) async throws {
        let requestAction = kind == .trustedDevice ? "Trusted-device code request" : "SMS code request"
        do {
            switch kind {
            case .trustedDevice:
                // JSON-first over /auth/verify/trusteddevice; the plist-era bag
                // endpoint only when the JSON route is not served (404/405/410).
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
                let (status, data) = try await twoFactorTransport(req, factor: kind, action: requestAction)
                if GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(status) {
                    let legacy = try await authRequest(try anisette.url(GrandSlamTwoFactorProtocol.legacyTrustedDeviceBagKey),
                                                       method: "GET", r: r)
                    _ = try await sendTwoFactor(legacy, factor: kind, action: requestAction)
                } else {
                    try evaluateTwoFactor(status: status, data: data, factor: kind, action: requestAction)
                }
            case .sms:
                let start = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.sessionPath)!, method: "GET", r: r, json: true)
                _ = try await sendTwoFactor(start, factor: kind, action: "SMS verification setup")
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
                _ = try await sendTwoFactor(req, factor: kind, action: requestAction)
            }
        } catch let error as SayoError {
            throw error
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: kind, action: requestAction, error: error))
        }
    }

    func submitCode(_ code: String, r: LoginResult, kind: SecondFactor) async throws {
        guard TwoFactorDiagnostics.isValidCode(code) else {
            throw SayoError(TwoFactorDiagnostics.invalidCodeMessage(for: kind))
        }
        let action = "Code verification"
        do {
            switch kind {
            case .trustedDevice:
                // JSON-first over /auth/verify/trusteddevice/securitycode; the
                // plist-era validateCode endpoint only when the JSON route is
                // not served (404/405/410).
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
                let (status, data) = try await twoFactorTransport(req, factor: kind, action: action)
                if GrandSlamTwoFactorProtocol.isLegacyOnlyStatus(status) {
                    var legacy = try await authRequest(try anisette.url(GrandSlamTwoFactorProtocol.legacyValidateCodeBagKey),
                                                       method: "GET", r: r)
                    legacy.setValue(code, forHTTPHeaderField: "security-code")
                    _ = try await sendTwoFactor(legacy, factor: kind, action: action)
                } else {
                    try evaluateTwoFactor(status: status, data: data, factor: kind, action: action)
                }
            case .sms:
                var req = try await authRequest(URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode))!,
                                                method: GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode),
                                                r: r, json: true)
                req.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
                _ = try await sendTwoFactor(req, factor: kind, action: action)
            }
        } catch let error as SayoError {
            throw error
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(factor: kind, action: action, error: error))
        }
    }

    func xcodeToken(_ r: LoginResult) async throws -> AppleSession {
        let app = "com.apple.gs.xcode.auth"
        let checksum = Crypto.hmac(r.sk, Data(("apptokens" + r.adsid + app).utf8))
        let resp = try await post(["app": [app], "c": r.c, "checksum": checksum,
                                   "o": "apptokens", "t": r.idmsToken, "u": r.adsid])
        guard let et = resp["et"] as? Data else { throw SayoError(L("Apple did not return an app token")) }
        let dec = try Crypto.gcmDecrypt(key: r.sk, et)
        guard let p = try PropertyListSerialization.propertyList(from: Self.plistBody(dec), format: nil) as? [String: Any],
              let t = p["t"] as? [String: Any], let x = t[app] as? [String: Any], let token = x["token"] as? String else {
            throw SayoError(L("Cannot read the Xcode token"))
        }
        var exp = Date().addingTimeInterval(3600 * 24 * 7)
        if let e = x["expiry"] as? Int { exp = Date(timeIntervalSince1970: TimeInterval(e) / 1000) }
        return AppleSession(adsid: r.adsid, idmsToken: r.idmsToken, xcodeToken: token, expiry: exp, email: email,
                            anisette: anisette.server)
    }
}

final class DeveloperAPI {
    let session: AppleSession
    let anisette: Anisette
    static let clientID = "XABBG36SBA"

    init(session: AppleSession, anisette: Anisette) {
        self.session = session
        self.anisette = anisette
    }

    func call(_ action: String, ios: Bool = true, _ params: [String: Any] = [:]) async throws -> [String: Any] {
        try await anisette.fresh()
        let path = ios ? "ios/\(action).action" : "\(action).action"
        var r = URLRequest(url: URL(string: "https://developerservices2.apple.com/services/QH65B2/\(path)?clientId=\(DeveloperAPI.clientID)")!)
        r.httpMethod = "POST"
        var body = params
        body["clientId"] = DeveloperAPI.clientID
        body["protocolVersion"] = "QH65B2"
        body["requestId"] = UUID().uuidString.uppercased()
        body["userLocale"] = ["en_US"]
        r.httpBody = try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
        anisette.apply(&r)
        r.setValue("en-us", forHTTPHeaderField: "Accept-Language")
        r.setValue(session.adsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
        r.setValue(session.xcodeToken, forHTTPHeaderField: "X-Apple-GS-Token")
        let (status, data) = try await AppleHTTP.send(r)
        let parsed = try? AppleHTTP.parse(data, status: status, where: "developer services (\(action))")
        if (status == 401 || status == 403) && parsed?["resultCode"] == nil {
            throw SayoError(L("Apple developer services refused the session. Sign in again.") + " (HTTP \(status))")
        }
        let p = try parsed ?? AppleHTTP.parse(data, status: status, where: "developer services (\(action))")
        let code = (p["resultCode"] as? Int) ?? 0
        if code != 0 {
            let msg = (p["userString"] as? String) ?? (p["resultString"] as? String) ?? "error \(code)"
            throw DevServicesError(code: code, message: msg)
        }
        return p
    }

    func teams() async throws -> [[String: Any]] {
        try await call("listTeams", ios: false)["teams"] as? [[String: Any]] ?? []
    }

    func ensureDevice(team: String, udid: String) async throws {
        let devices = try await call("listDevices", ["teamId": team])["devices"] as? [[String: Any]] ?? []
        if devices.contains(where: { ($0["deviceNumber"] as? String)?.uppercased() == udid.uppercased() }) { return }
        _ = try await call("addDevice", ["teamId": team, "deviceNumber": udid, "name": UIDevice.current.name])
    }

    enum CertificateOutcome {
        case ready(Data)
        /// Apple's certificate limit is reached; the user picks what to revoke (as iLoader does).
        case limitReached([[String: Any]])
    }

    static let machineName = "KlyxSign"

    /// iLoader's approach: one key per Apple ID, reused. If the account still has a SayoSign
    /// certificate for that key, use it as is; otherwise request a new one. Nothing is revoked
    /// here: when Apple says the limit is reached, the caller asks the user what to revoke.
    func obtainCertificate(team: String, key: SecKey) async throws -> CertificateOutcome {
        guard let pub = LocalCA.publicDER(key) else { throw SayoError(L("Cannot create key")) }
        let existing = try await call("listAllDevelopmentCerts", ["teamId": team])["certificates"] as? [[String: Any]] ?? []
        for c in existing where (c["machineName"] as? String) == DeveloperAPI.machineName {
            if let content = c["certContent"] as? Data, DeveloperAPI.publicKey(ofCertificate: content) == pub { return .ready(content) }
        }
        var tbs = sayo_buf()
        let rc = pub.withUnsafeBytes { sayo_csr_info($0.bindMemory(to: UInt8.self).baseAddress, pub.count, "KlyxSign", &tbs) }
        guard rc == 0, let tp = tbs.data else { sayo_buf_free(&tbs); throw SayoError(L("Cannot create CSR")) }
        let tbsData = Data(bytes: tp, count: tbs.len)
        sayo_buf_free(&tbs)
        guard let sig = LocalCA.sign(key, tbsData) else { throw SayoError(L("Cannot sign CSR")) }
        var csr = sayo_buf()
        _ = tbsData.withUnsafeBytes { t in
            sig.withUnsafeBytes { sg in
                sayo_csr_finish(t.bindMemory(to: UInt8.self).baseAddress, tbsData.count, sg.bindMemory(to: UInt8.self).baseAddress, sig.count, &csr)
            }
        }
        guard let cp = csr.data else { throw SayoError(L("Cannot create CSR")) }
        let csrDER = Data(bytes: cp, count: csr.len)
        sayo_buf_free(&csr)
        let b64 = csrDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN CERTIFICATE REQUEST-----\n\(b64)\n-----END CERTIFICATE REQUEST-----\n"
        let submit: [String: Any]
        do {
            submit = try await call("submitDevelopmentCSR", ["teamId": team, "csrContent": pem,
                                                              "machineId": UUID().uuidString.uppercased(),
                                                              "machineName": DeveloperAPI.machineName])
        } catch let e as DevServicesError where e.code == 7460 {
            return .limitReached(existing.filter { ($0["serialNumber"] as? String)?.isEmpty == false })
        }
        let req = submit["certRequest"] as? [String: Any] ?? [:]
        let requestID = req["certRequestId"] as? String ?? req["certificateId"] as? String
        let serial = req["serialNumber"] as? String
        if let content = req["certContent"] as? Data { return .ready(content) }
        for _ in 0..<5 {
            let all = try await call("listAllDevelopmentCerts", ["teamId": team])["certificates"] as? [[String: Any]] ?? []
            if let match = all.first(where: { c in
                (requestID != nil && (c["certificateId"] as? String) == requestID) || (serial != nil && (c["serialNumber"] as? String) == serial)
                    || ((c["certContent"] as? Data).map { DeveloperAPI.publicKey(ofCertificate: $0) == pub } ?? false)
            }), let content = match["certContent"] as? Data {
                return .ready(content)
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        throw SayoError(L("Apple did not return the certificate"))
    }

    /// The certificate's public key in the same form as LocalCA.publicDER (PKCS#1 for RSA).
    static func publicKey(ofCertificate der: Data) -> Data? {
        guard let c = SecCertificateCreateWithData(nil, der as CFData), let k = SecCertificateCopyKey(c) else { return nil }
        return SecKeyCopyExternalRepresentation(k, nil) as Data?
    }

    func profile(team: String, bundleID: String, name: String) async throws -> Data {
        let ids = try await call("listAppIds", ["teamId": team])["appIds"] as? [[String: Any]] ?? []
        var appIdId = ids.first(where: { ($0["identifier"] as? String) == bundleID })?["appIdId"] as? String
        if appIdId == nil {
            let clean = name.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == " " }
            let display = String(String.UnicodeScalarView(clean)).trimmingCharacters(in: .whitespaces)
            let resp = try await call("addAppId", ["teamId": team, "identifier": bundleID, "name": display.isEmpty ? "KlyxSign App" : display])
            appIdId = (resp["appId"] as? [String: Any])?["appIdId"] as? String
        }
        guard let aid = appIdId else { throw SayoError(L("Cannot register the App ID")) }
        let resp = try await call("downloadTeamProvisioningProfile", ["teamId": team, "appIdId": aid])
        guard let p = resp["provisioningProfile"] as? [String: Any], let enc = p["encodedProfile"] as? Data else {
            throw SayoError(L("Apple did not return a provisioning profile"))
        }
        return enc
    }
}

/// Serial numbers as Apple lists them vs. as read from the certificate (case, colons, leading zeros).
func sameSerial(_ a: String, _ b: String) -> Bool {
    func norm(_ s: String) -> Substring { s.uppercased().replacingOccurrences(of: ":", with: "").drop { $0 == "0" } }
    let x = norm(a), y = norm(b)
    return !x.isEmpty && x == y
}

enum AppleAccount {
    static func keyTag(_ id: UUID) -> Data {
        // Certificates made since the iLoader-style sign-in share their Apple ID's key.
        if let shared = Keychain.get("appleid.keytag." + id.uuidString) { return Data(shared.utf8) }
        return Data("com.klyxsign.app.appleid.\(id.uuidString)".utf8)
    }

    /// One signing key per Apple ID, reused across sign-ins (like iLoader).
    static func accountKeyTag(_ email: String) -> String {
        let h = Crypto.sha256(Data(email.lowercased().utf8)).map { String(format: "%02x", $0) }.joined()
        return "com.klyxsign.app.appleid.key." + h
    }

    static func saveSession(_ s: AppleSession, for id: UUID) throws {
        let data = try JSONEncoder().encode(s)
        try Keychain.storeVerified(String(decoding: data, as: UTF8.self), for: "appleid.session." + id.uuidString)
    }

    static func session(for id: UUID) -> AppleSession? {
        guard let s = Keychain.get("appleid.session." + id.uuidString), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(AppleSession.self, from: d)
    }

    static func profile(for cert: StoredCertificate, bundleID: String, name: String, anisetteURL: String) async throws -> (Data, String) {
        guard let s = session(for: cert.id) else { throw SayoError(L("Sign in to your Apple ID again")) }
        if s.expiry < Date() { throw SayoError(L("Your Apple ID session expired, sign in again")) }
        let ani = try await Anisette.fetch(s.anisette ?? anisetteURL)
        let api = DeveloperAPI(session: s, anisette: ani)
        let team = cert.profile.teamID
        // Signing in again (here, on the desktop or in another sideloading tool) can revoke
        // this certificate; a revoked one only shows up as "Unable to install" later.
        let alive = try await api.call("listAllDevelopmentCerts", ["teamId": team])["certificates"] as? [[String: Any]] ?? []
        if !alive.contains(where: { sameSerial(($0["serialNumber"] as? String) ?? "", cert.details.serial) }) {
            throw SayoError(L("This Apple ID certificate was revoked, probably by signing in somewhere else. Delete it and sign in to your Apple ID again."))
        }
        let finalID = bundleID.hasSuffix("." + team) ? bundleID : bundleID + "." + team
        let data = try await api.profile(team: team, bundleID: finalID, name: name)
        return (data, finalID)
    }
}

extension Notification.Name {
    static let sayoUDID = Notification.Name("com.klyxsign.app.udid")
}

/// An error from Apple's developer services, with its result code (7460: certificate limit).
struct DevServicesError: LocalizedError {
    let code: Int
    let message: String
    var errorDescription: String? { "\(message) (\(code))" }
}
