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

import Foundation

@MainActor
final class DeviceTransportService: ObservableObject, DeviceTransportPort {

    private let service: LocalTransferService

    @Published private(set) var isRunning = false
    @Published private(set) var endpoint: URL?

    init(service: LocalTransferService = .shared) {
        self.service = service
        self.endpoint = service.uploadURL
    }

    func start() async throws {
        // `start()` returns only once the listener has settled (ready/failed), so
        // `uploadURL` below is authoritative — the old code read it while the
        // listener was still `.starting` and threw "could not start" every time.
        await service.start()
        isRunning = service.uploadURL != nil
        endpoint = service.uploadURL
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
    }

    func setIncomingHandler(_ handler: @escaping (URL) -> Void) {
        service.onFileReceived = handler
    }

    /// Remote-IPA fetch for the deep link. Deliberately here rather than in the link
    /// handler: `App/KlyxDeepLink.swift` routes, it does not do I/O.
    func downloadIPA(from remote: URL) async throws -> URL {
        let (temporary, response) = try await URLSession.shared.download(from: remote)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw TransportError.httpStatus(http.statusCode)
        }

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

        // An earlier file may still be awaiting confirmation. Don't replace it
        // with a different download under the same displayed name.
        let fm = FileManager.default
        let filename = URL(fileURLWithPath: name).lastPathComponent
        var destination = KlyxPaths.inbox.appendingPathComponent(filename)
        if fm.fileExists(atPath: destination.path) {
            destination = KlyxPaths.inbox.appendingPathComponent(UUID().uuidString + "-" + filename)
        }
        try fm.moveItem(at: temporary, to: destination)
        return destination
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
        }
    }
}
