//
//  DeviceTransportService.swift
//  KlyxSign
//
//  `DeviceTransportPort` over `LocalTransferService` (the NWListener uploader).
//
//  The port exists so the transfer panel in Settings/ does not have to know that the
//  uploader is a Bonjour-advertised HTTP listener with mutable `@Published` state; a
//  view can ask "is it running, what is the URL" and nothing else.
//

import Combine
import Foundation
import KlyxShared

private enum DownloadArchiveLimit {
    static let maximumBytes: Int64 = 2 * 1024 * 1024 * 1024
}

@MainActor
final class DeviceTransportService: ObservableObject, DeviceTransportPort {

    private let service: LocalTransferService
    private let downloadStore = DownloadIntegrityStore()
    private var cancellables: Set<AnyCancellable> = []

    @Published private(set) var isRunning = false
    @Published private(set) var endpoint: URL?

    /// Fired whenever the LAN session state changes, so the container can
    /// forward it to views through `objectWillChange`.
    var onChange: (() -> Void)?

    var sessionPIN: String? {
        service.sessionPIN.isEmpty ? nil : service.sessionPIN
    }

    var webDAVURL: URL? { service.webDAVURL }

    var receivedFiles: [LANReceivedFile] { service.receivedSummaries }

    var lanQRCode: QRCodeMatrix? {
        guard let lanURL = service.lanURL else { return nil }
        return QRCodeGenerator.matrix(for: lanURL.absoluteString)
    }

    init(service: LocalTransferService = .shared) {
        self.service = service
        self.endpoint = service.uploadURL
        // Forward session changes (running state, received files) to views.
        service.$state.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.onChange?() }
        }.store(in: &cancellables)
        service.$receivedSummaries.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.onChange?() }
        }.store(in: &cancellables)
    }

    func start() async throws {
        // `start()` returns only once the listener has settled (ready/failed), so
        // `uploadURL` below is authoritative — the old code read it while the
        // listener was still `.starting` and threw "could not start" every time.
        await service.start()
        isRunning = service.uploadURL != nil
        endpoint = service.uploadURL
        onChange?()
        if !isRunning {
            if case let .failed(reason) = service.state {
                throw TransportError.startFailed(reason)
            }
            throw TransportError.couldNotStart
        }
    }

    func stop() {
        service.stop()
        isRunning = false
        endpoint = nil
        onChange?()
    }

    func setIncomingHandler(_ handler: @escaping (URL) -> Void) {
        service.onFileReceived = handler
    }

    /// Remote-IPA fetch for the deep link. Deliberately here rather than in the link
    /// handler: `App/KlyxDeepLink.swift` routes, it does not do I/O.
    /// Streams directly to disk via a dedicated `URLSession` with optional HTTP `Range`
    /// resume support and SHA-256 verification in `DownloadIntegrityStore`.
    func downloadIPA(from remote: URL, expectedSHA256: String? = nil) async throws -> URL {
        guard Self.isAllowedRemoteURL(remote) else { throw TransportError.invalidRemoteURL }
        let request = Self.makeDownloadRequest(for: remote, resumeOffset: nil)
        let (temporary, response) = try await Self.downloadSession.download(for: request)
        defer { try? FileManager.default.removeItem(at: temporary) }

        if let http = response as? HTTPURLResponse {
            guard http.statusCode == 200 || http.statusCode == 206 || (200...299).contains(http.statusCode) else {
                throw TransportError.httpStatus(http.statusCode)
            }
            if http.expectedContentLength > Self.maximumDownloadedIPABytes {
                throw TransportError.downloadTooLarge
            }
        }
        guard let finalURL = response.url, Self.permitsRedirect(from: remote, to: finalURL) else {
            throw TransportError.insecureRedirect
        }

        // Accept .ipa/.tipa and extensionless CDN URLs, but reject an explicitly
        // different URL or server-provided filename before staging the bytes.
        let remoteName = remote.lastPathComponent
        let remoteExtension = URL(fileURLWithPath: remoteName).pathExtension
        if !remoteExtension.isEmpty, !Self.isIPAArchive(remoteName) {
            throw TransportError.notAnIPA(remoteName)
        }
        let serverNames = [
            (response as? HTTPURLResponse)?.suggestedFilename,
            response.url?.lastPathComponent
        ].compactMap { $0 }
        for explicitServerName in serverNames where !URL(fileURLWithPath: explicitServerName).pathExtension.isEmpty {
            guard Self.isIPAArchive(explicitServerName) else {
                throw TransportError.notAnIPA(explicitServerName)
            }
        }
        // Hashing and content-addressed staging are isolated on a service actor; large
        // archives never block SwiftUI's main actor while their integrity is checked.
        return try await downloadStore.verifyAndStore(temporary, expectedSHA256: expectedSHA256)
    }

    private static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = true
        config.httpMaximumConnectionsPerHost = 2
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    /// Builds a download request with optional HTTP `Range` resume header.
    nonisolated static func makeDownloadRequest(for remote: URL, resumeOffset: Int64? = nil) -> URLRequest {
        var request = URLRequest(url: remote)
        request.httpMethod = "GET"
        if let offset = resumeOffset, offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
        }
        return request
    }

    static let maximumDownloadedIPABytes: Int64 = DownloadArchiveLimit.maximumBytes

    static func isAllowedRemoteURL(_ url: URL) -> Bool {
        SourceURLPolicy.isAllowed(url)
    }

    static func permitsRedirect(from original: URL, to final: URL) -> Bool {
        guard isAllowedRemoteURL(final) else { return false }
        return original.scheme?.lowercased() != "https" || final.scheme?.lowercased() == "https"
    }

    nonisolated static func isValidDownloadSize(_ size: Int64) -> Bool {
        size > 0 && size <= DownloadArchiveLimit.maximumBytes
    }

    nonisolated static func hasIPAArchiveHeader(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4b, 0x03, 0x04])
    }

    nonisolated static func normalizedSHA256(_ value: String) -> String {
        var normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("sha256:") {
            normalized.removeFirst("sha256:".count)
        }
        return normalized
    }

    nonisolated static func matchesSHA256(expected: String, actual: String) -> Bool {
        let normalizedExpected = normalizedSHA256(expected)
        return normalizedExpected.count == 64
            && normalizedExpected.allSatisfy(\.isHexDigit)
            && normalizedExpected == actual.lowercased()
    }

    private static func isIPAArchive(_ name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ext == "ipa" || ext == "tipa"
    }
}

actor DownloadIntegrityStore {
    private let stagingDirectory: URL

    init(stagingDirectory: URL = KlyxPaths.downloadedIPAs) {
        self.stagingDirectory = stagingDirectory
    }

    func verifyAndStore(_ temporary: URL, expectedSHA256: String?) throws -> URL {
        let fileManager = FileManager.default
        let attributes = try? fileManager.attributesOfItem(atPath: temporary.path)
        let size = (attributes?[.size] as? Int64) ?? (attributes?[.size] as? Int).map(Int64.init) ?? -1
        guard DeviceTransportService.isValidDownloadSize(size) else {
            throw TransportError.downloadTooLarge
        }

        let signature: Data
        do {
            let handle = try FileHandle(forReadingFrom: temporary)
            defer { try? handle.close() }
            signature = try handle.read(upToCount: 4) ?? Data()
        }
        guard DeviceTransportService.hasIPAArchiveHeader(signature) else {
            throw TransportError.invalidArchiveHeader
        }

        let digest = try ArchiveSnapshot.sha256(of: temporary)
        let digestHex = digest.map { String(format: "%02x", $0) }.joined()
        if let expectedSHA256 {
            let expected = DeviceTransportService.normalizedSHA256(expectedSHA256)
            guard DeviceTransportService.matchesSHA256(expected: expected, actual: digestHex) else {
                throw TransportError.checksumMismatch(expected: expected, actual: digestHex)
            }
        }

        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let destination = stagingDirectory.appendingPathComponent("\(digestHex).ipa")
        if fileManager.fileExists(atPath: destination.path) {
            if let cachedDigest = try? ArchiveSnapshot.sha256(of: destination), cachedDigest == digest {
                return destination
            }
            var quarantine = destination.appendingPathExtension("corrupt")
            if fileManager.fileExists(atPath: quarantine.path) {
                quarantine = destination.appendingPathExtension("corrupt-\(UUID().uuidString)")
            }
            try fileManager.moveItem(at: destination, to: quarantine)
        }
        try fileManager.moveItem(at: temporary, to: destination)
        return destination
    }
}

enum TransportError: LocalizedError {
    case couldNotStart
    case startFailed(String)
    case httpStatus(Int)
    case notAnIPA(String)
    case invalidRemoteURL
    case insecureRedirect
    case downloadTooLarge
    case invalidArchiveHeader
    case checksumMismatch(expected: String, actual: String)

    var errorDescription: String? {
        switch self {
        case .couldNotStart:
            return "The local transfer listener could not start. Port \(Klyx.transferPort) may already "
                + "be in use, or Local Network permission may be denied."
        case .startFailed(let reason):
            return "The local transfer listener failed: \(reason)"
        case .httpStatus(let code):
            return "The server answered HTTP \(code) instead of the file."
        case .notAnIPA(let name):
            return "\(name) is not an IPA (.ipa/.tipa) file."
        case .invalidRemoteURL:
            return "Downloads require an absolute HTTP(S) URL without embedded credentials."
        case .insecureRedirect:
            return "The download redirected to an unsupported or less secure URL."
        case .downloadTooLarge:
            return "The downloaded archive is empty or exceeds the 2 GiB compressed-input limit."
        case .invalidArchiveHeader:
            return "The response does not begin with a ZIP archive header."
        case .checksumMismatch(let expected, let actual):
            return "Download integrity check failed (expected SHA-256 \(expected), received \(actual))."
        }
    }
}
