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
        await service.start()
        isRunning = service.uploadURL != nil
        endpoint = service.uploadURL
        if !isRunning {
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
        let name = remote.lastPathComponent.isEmpty ? "download.ipa" : remote.lastPathComponent
        guard name.lowercased().hasSuffix(".ipa") else {
            throw TransportError.notAnIPA(name)
        }
        let destination = KlyxPaths.inbox.appendingPathComponent(name)
        let fm = FileManager.default
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: temporary, to: destination)
        return destination
    }
}

enum TransportError: LocalizedError {
    case couldNotStart
    case httpStatus(Int)
    case notAnIPA(String)

    var errorDescription: String? {
        "The local transfer listener could not start. Port \(Klyx.transferPort) may already "
            + "be in use, or Local Network permission may be denied."
    }
}
