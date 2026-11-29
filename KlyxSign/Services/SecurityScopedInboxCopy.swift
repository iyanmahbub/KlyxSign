//
// Copies external document-provider URLs into app-owned storage before async work begins.
// Coordinated disk I/O runs inside a dedicated Swift actor so asynchronous callers
// never block `@MainActor`. All filesystem access stays in the Services layer.
//

import Foundation
import KlyxShared

actor SecurityScopedInboxCoordinator {
    static let shared = SecurityScopedInboxCoordinator()

    func coordinatedCopy(from source: URL,
                         into stagingDirectory: URL,
                         documentsDirectory: URL) throws -> URL {
        try SecurityScopedInboxCopy.performCoordinatedCopy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documentsDirectory
        )
    }
}

enum SecurityScopedInboxCopy {
    /// Synchronous coordinated copy for immediate security-scoped callbacks
    /// (for example, `onOpenURL` before the incoming security scope expires).
    static func copy(from source: URL,
                     into stagingDirectory: URL,
                     documentsDirectory: URL = KlyxPaths.documents) throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        return try performCoordinatedCopy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documentsDirectory
        )
    }

    /// Captures security-scoped access synchronously on the caller and offloads
    /// coordinated file copying to `SecurityScopedInboxCoordinator`.
    static func copyAsync(from source: URL,
                          into stagingDirectory: URL,
                          documentsDirectory: URL = KlyxPaths.documents) async throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        return try await SecurityScopedInboxCoordinator.shared.coordinatedCopy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documentsDirectory
        )
    }

    fileprivate static func performCoordinatedCopy(from source: URL,
                                                   into stagingDirectory: URL,
                                                   documentsDirectory: URL) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let destination = stagingDirectory.appendingPathComponent(source.lastPathComponent)
        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            do {
                if fileManager.fileExists(atPath: destination.path) {
                    try fileManager.removeItem(at: destination)
                }
                try fileManager.copyItem(at: coordinatedURL, to: destination)
            } catch {
                copyError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }

        // iOS-created Inbox files are temporary handoff copies. Remove one only after
        // its app-owned copy has succeeded; never create or write in Documents/Inbox.
        if isInsideSystemInbox(source, documentsDirectory: documentsDirectory) {
            try? fileManager.removeItem(at: source)
        }
        return destination
    }

    private static func isInsideSystemInbox(_ source: URL, documentsDirectory: URL) -> Bool {
        let inbox = documentsDirectory
            .appendingPathComponent("Inbox", isDirectory: true)
            .standardizedFileURL
            .path
        let sourcePath = source.standardizedFileURL.path
        return sourcePath == inbox || sourcePath.hasPrefix(inbox + "/")
    }
}
