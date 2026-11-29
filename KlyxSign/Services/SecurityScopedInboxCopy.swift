//
// Copies external document-provider URLs into app-owned storage before async work begins.
//

import Foundation

enum SecurityScopedInboxCopy {
    static func copy(from source: URL, into inbox: URL) throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let didStart = source.startAccessingSecurityScopedResource()
        defer {
            if didStart { source.stopAccessingSecurityScopedResource() }
        }

        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let destination = inbox.appendingPathComponent(UUID().uuidString + "-" + source.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            do {
                try FileManager.default.copyItem(at: coordinatedURL, to: destination)
            } catch {
                copyError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        return destination
    }
}
