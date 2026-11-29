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

@MainActor
final class DeviceTransportService: ObservableObject, DeviceTransportPort {

    private let service: LocalTransferService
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
    func downloadIPA(from remote: URL) async throws -> URL {
        guard Self.isAllowedRemoteURL(remote) else { throw TransportError.invalidRemoteURL }
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        defer { try? FileManager.default.removeItem(at: temporary) }
        if let http = response as? HTTPURLResponse {
            guard (200...299).contains(http.statusCode) else { throw TransportError.httpStatus(http.statusCode) }
            if http.expectedContentLength > Self.maximumDownloadedIPABytes {
                throw TransportError.downloadTooLarge
            }
        }
        guard let finalURL = response.url, Self.permitsRedirect(from: remote, to: finalURL) else {
            throw TransportError.insecureRedirect
        }
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: temporary.path)[.size]) as? Int64 ?? -1
        guard Self.isValidDownloadSize(size) else { throw TransportError.downloadTooLarge }
        let signature: Data
        do {
            let handle = try FileHandle(forReadingFrom: temporary)
            defer { try? handle.close() }
            signature = try handle.read(upToCount: 4) ?? Data()
        }
        guard Self.hasIPAArchiveHeader(signature) else { throw TransportError.invalidArchiveHeader }

        // Accept .ipa and .tipa (both are IPA zips). CDN/redirect URLs often carry
        // no usable extension in the original URL; fall back to the server's
        // suggested name, and treat an extensionless name as an archive instead of
        // rejecting a download that is perfectly fine.
        var name = remote.lastPathComponent
        if !Self.isIPAArchive(name),
           let suggested = (response as? HTTPURLResponse)?.suggestedFilename ?? response.url?.lastPathComponent,
           Self.isIPAArchive(suggested) {
            name = suggested
        }
        if name.isEmpty {
            name = "download.ipa"
        } else if !Self.isIPAArchive(name) {
            if URL(fileURLWithPath: name).pathExtension.isEmpty {
                name += ".ipa"
            } else {
                throw TransportError.notAnIPA(name)
            }
        }

        // Keep a stable, user-recognizable name; a fresh import replaces an older
        // staged copy with that name instead of creating another Documents/Inbox file.
        let stagingDirectory = KlyxPaths.stagedIPAs
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        let destination = stagingDirectory.appendingPathComponent(URL(fileURLWithPath: name).lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: temporary, to: destination)
        return destination
    }

    static let maximumDownloadedIPABytes: Int64 = 2 * 1024 * 1024 * 1024

    static func isAllowedRemoteURL(_ url: URL) -> Bool {
        SourceURLPolicy.isAllowed(url)
    }

    static func permitsRedirect(from original: URL, to final: URL) -> Bool {
        guard isAllowedRemoteURL(final) else { return false }
        return original.scheme?.lowercased() != "https" || final.scheme?.lowercased() == "https"
    }

    static func isValidDownloadSize(_ size: Int64) -> Bool {
        size > 0 && size <= maximumDownloadedIPABytes
    }

    static func hasIPAArchiveHeader(_ data: Data) -> Bool {
        data.starts(with: [0x50, 0x4b, 0x03, 0x04])
    }

    private static func isIPAArchive(_ name: String) -> Bool {
        let ext = URL(fileURLWithPath: name).pathExtension.lowercased()
        return ext == "ipa" || ext == "tipa"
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
        }
    }
}
