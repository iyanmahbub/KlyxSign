//
// Copies external document-provider URLs into app-owned storage before async work begins.
// Coordinated disk I/O runs inside a dedicated Swift actor (`SecurityScopedInboxCoordinator`)
// so asynchronous callers never block `@MainActor`.
//

import Foundation

actor SecurityScopedInboxCoordinator {
    static let shared = SecurityScopedInboxCoordinator()

    func coordinatedCopy(from source: URL, into inbox: URL) throws -> URL {
        try SecurityScopedInboxCopy.performCoordinatedCopy(from: source, into: inbox)
    }
}

enum SecurityScopedInboxCopy {
    /// Synchronous coordinated copy for immediate security-scoped callbacks
    /// (e.g. `onOpenURL` before the incoming security scope expires).
    static func copy(from source: URL, into inbox: URL) throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let didStart = source.startAccessingSecurityScopedResource()
        defer {
            if didStart { source.stopAccessingSecurityScopedResource() }
        }

        return try performCoordinatedCopy(from: source, into: inbox)
    }

    /// Captures security-scoped access synchronously on the caller and offloads
    /// coordinated file copying to `SecurityScopedInboxCoordinator`.
    static func copyAsync(from source: URL, into inbox: URL) async throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let didStart = source.startAccessingSecurityScopedResource()
        defer {
            if didStart { source.stopAccessingSecurityScopedResource() }
        }

        return try await SecurityScopedInboxCoordinator.shared.coordinatedCopy(from: source, into: inbox)
    }

    fileprivate static func performCoordinatedCopy(from source: URL, into inbox: URL) throws -> URL {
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
