import CryptoKit
import Foundation
import KlyxShared

/// Bind review and use to the same bytes. This is a local receipt, not a
/// publisher checksum. Only the private snapshot, never the mutable source,
/// goes to the extractor. The caller owns the scratch directory and cleanup.
enum ArchiveSnapshot {
    private static let limit = 2 * 1024 * 1024 * 1024 // same compressed limit as zip.c

    static func extract(_ source: URL, into tree: URL, expected: Data? = nil) throws -> ReviewedIPA {
        let fm = FileManager.default
        let snapshot = tree.deletingLastPathComponent().appendingPathComponent(UUID().uuidString + ".ipa")
        guard source.isFileURL,
              try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw KlyxSignError("Choose a regular IPA file.")
        }
        guard fm.createFile(atPath: snapshot.path, contents: nil) else { throw KlyxSignError("Cannot stage the IPA for inspection.") }
        defer { try? fm.removeItem(at: snapshot) }
        let digest = try copyAndHash(source, to: snapshot)
        if let expected, expected != digest { throw KlyxSignError("The IPA changed after review. Inspect it again.") }
        guard hasZIPLocalFileHeader(snapshot) else {
            throw KlyxSignError("This file does not begin with the required IPA ZIP header.")
        }
        try ArchiveExtractor.extractZip(at: snapshot, to: tree)
        try removeAppleDoubleEntries(in: tree)
        return ReviewedIPA(url: source, sha256: digest)
    }

    private static func hasZIPLocalFileHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 4))?.starts(with: [0x50, 0x4b, 0x03, 0x04]) == true
    }

    private static func removeAppleDoubleEntries(in root: URL) throws {
        let fileManager = FileManager.default
        guard let enumerator = fileManager.enumerator(at: root, includingPropertiesForKeys: nil, options: []) else {
            return
        }
        var appleDoubleURLs: [URL] = []
        for case let url as URL in enumerator where url.lastPathComponent.hasPrefix("._") {
            appleDoubleURLs.append(url)
        }
        for url in appleDoubleURLs {
            try fileManager.removeItem(at: url)
        }
    }

    private static func copyAndHash(_ source: URL, to destination: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        var hash = SHA256()
        var size = 0
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            size += chunk.count
            guard size <= limit else { throw KlyxSignError("This IPA exceeds the 2 GiB compressed input limit.") }
            try output.write(contentsOf: chunk)
            hash.update(data: chunk)
        }
        try output.synchronize()
        return Data(hash.finalize())
    }

    static func sha256(of source: URL) throws -> Data {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        return Data(hash.finalize())
    }
}
