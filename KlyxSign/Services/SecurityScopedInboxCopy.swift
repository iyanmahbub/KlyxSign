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
                         documentsDirectory: URL,
                         destinationFileName: String?) throws -> URL {
        try SecurityScopedInboxCopy.performCoordinatedCopy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documentsDirectory,
            destinationFileName: destinationFileName
        )
    }
}

enum SecurityScopedInboxCopy {
    /// Synchronous coordinated copy for immediate security-scoped callbacks
    /// (for example, `onOpenURL` before the incoming security scope expires).
    static func copy(from source: URL,
                     into stagingDirectory: URL,
                     documentsDirectory: URL = KlyxPaths.documents,
                     destinationFileName: String? = nil) throws -> URL {
        guard source.isFileURL else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }

        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        return try performCoordinatedCopy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documentsDirectory,
            destinationFileName: destinationFileName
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
            documentsDirectory: documentsDirectory,
            destinationFileName: nil
        )
    }

    fileprivate static func performCoordinatedCopy(from source: URL,
                                                   into stagingDirectory: URL,
                                                   documentsDirectory: URL,
                                                   destinationFileName: String?) throws -> URL {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let fileName = destinationFileName ?? source.lastPathComponent
        guard !fileName.isEmpty, fileName != ".", fileName != "..",
              !fileName.contains("/"), !fileName.contains("\\") else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let destination = stagingDirectory.appendingPathComponent(fileName)
        let temporary = stagingDirectory.appendingPathComponent(".incoming-\(UUID().uuidString)")
        defer { try? fileManager.removeItem(at: temporary) }

        var coordinationError: NSError?
        var copyError: Error?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        coordinator.coordinate(readingItemAt: source, options: [], error: &coordinationError) { coordinatedURL in
            do {
                try fileManager.copyItem(at: coordinatedURL, to: temporary)
            } catch {
                copyError = error
            }
        }

        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }

        // Commit only after the coordinated copy has fully succeeded. Replacing an
        // existing same-name file atomically means a cancelled/broken import cannot
        // destroy the last usable staged item.
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: temporary,
                                              backupItemName: nil, options: [])
        } else {
            try fileManager.moveItem(at: temporary, to: destination)
        }

        // iOS-created Inbox files are temporary handoff copies. Remove one only after
        // its app-owned copy has committed; never create or write in Documents/Inbox.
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
