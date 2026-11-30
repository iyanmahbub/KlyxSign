//
//  GuestSandboxArchiveCodec.swift
//  KlyxSign/Storage
//
//  Pure filesystem export/restore, exclusion filter, SHA-256 checksum verification,
//  and rollback-safe directory swap helpers for `GuestSandboxBackupService`.
//

import CryptoKit
import Foundation
import KlyxShared

extension GuestSandboxBackupService {

    /// Pure filesystem export helper packaging `Documents/` and `Library/` (excluding
    /// ephemeral `Caches/` and `tmp/`) into a `.klyxappbackup` ZIP with `backup-manifest.json`.
    nonisolated static func exportSandboxDirectory(sandboxRoot: URL,
                                                   guestID: String,
                                                   bundleID: String,
                                                   timestamp: Date = Date(),
                                                   exportDirectory: URL,
                                                   workDirectory: URL) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sandboxRoot.path, isDirectory: &isDir), isDir.boolValue else {
            throw GuestSandboxBackupError.sandboxMissing(guestID)
        }

        try fm.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
        let jobRoot = workDirectory.appendingPathComponent("sandbox-export-\(UUID().uuidString)", isDirectory: true)
        let stageDir = jobRoot.appendingPathComponent("stage", isDirectory: true)
        try fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: jobRoot) }

        var records: [GuestSandboxBackupFileRecord] = []
        for topFolder in ["Documents", "Library"] {
            let sourceSubdir = sandboxRoot.appendingPathComponent(topFolder, isDirectory: true)
            var subIsDir: ObjCBool = false
            guard fm.fileExists(atPath: sourceSubdir.path, isDirectory: &subIsDir), subIsDir.boolValue else {
                continue
            }
            let stagedSubdir = stageDir.appendingPathComponent(topFolder, isDirectory: true)
            try fm.createDirectory(at: stagedSubdir, withIntermediateDirectories: true)
            try collectAndStageFiles(
                in: sourceSubdir,
                relativePrefix: topFolder,
                into: stageDir,
                records: &records
            )
        }

        records.sort { $0.relativePath < $1.relativePath }
        let manifest = GuestSandboxBackupManifest(
            formatVersion: GuestSandboxBackupManifest.currentFormatVersion,
            bundleID: bundleID,
            guestID: guestID,
            timestamp: timestamp,
            fileCount: records.count,
            files: records
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let manifestData = try encoder.encode(manifest)
        let manifestURL = stageDir.appendingPathComponent(manifestFileName)
        try manifestData.write(to: manifestURL, options: .atomic)

        let safeBundle = sanitizeFileComponent(bundleID)
        let stamp = Int(timestamp.timeIntervalSince1970)
        let outputName = "\(safeBundle)-\(stamp)-\(UUID().uuidString.prefix(8)).\(backupFileExtension)"
        let destinationURL = exportDirectory.appendingPathComponent(outputName)
        try? fm.removeItem(at: destinationURL)

        do {
            try ArchiveExtractor.createZip(from: stageDir, to: destinationURL, compressionLevel: 6)
        } catch {
            throw GuestSandboxBackupError.archiveFailed(error.localizedDescription)
        }
        return destinationURL
    }

    /// Pure filesystem restore helper validating manifest, bundle ID compatibility,
    /// path whitelist, and SHA-256 digests before atomically swapping `Documents/` and `Library/`.
    @discardableResult
    nonisolated static func restoreSandboxDirectory(from archiveURL: URL,
                                                    into sandboxRoot: URL,
                                                    expectedGuestID: String,
                                                    expectedBundleID: String,
                                                    workDirectory: URL) throws -> GuestSandboxRestoreReport {
        let fm = FileManager.default
        guard fm.fileExists(atPath: archiveURL.path) else {
            throw GuestSandboxBackupError.invalidArchive("Backup file does not exist.")
        }

        let jobRoot = workDirectory.appendingPathComponent("sandbox-restore-\(UUID().uuidString)", isDirectory: true)
        let snapshotArchive = jobRoot.appendingPathComponent("input.\(backupFileExtension)")
        let unpackedDir = jobRoot.appendingPathComponent("unpacked", isDirectory: true)
        try fm.createDirectory(at: unpackedDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: jobRoot) }

        try fm.copyItem(at: archiveURL, to: snapshotArchive)
        do {
            try ArchiveExtractor.extractZip(at: snapshotArchive, to: unpackedDir)
        } catch {
            throw GuestSandboxBackupError.invalidArchive(error.localizedDescription)
        }

        let manifest = try loadAndValidateManifest(in: unpackedDir, expectedBundleID: expectedBundleID)
        try verifyExtractedTreeMatchesManifest(unpackedDir: unpackedDir, manifest: manifest)
        try swapSandboxDirectories(from: unpackedDir, into: sandboxRoot, rollbackRoot: jobRoot)

        return GuestSandboxRestoreReport(
            guestID: expectedGuestID,
            bundleID: expectedBundleID,
            restoredFileCount: manifest.fileCount,
            restoredBytes: manifest.totalBytes,
            backupTimestamp: manifest.timestamp
        )
    }

    nonisolated private static func loadAndValidateManifest(
        in unpackedDir: URL,
        expectedBundleID: String
    ) throws -> GuestSandboxBackupManifest {
        let manifestURL = unpackedDir.appendingPathComponent(manifestFileName)
        guard FileManager.default.fileExists(atPath: manifestURL.path) else {
            throw GuestSandboxBackupError.missingManifest
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest: GuestSandboxBackupManifest
        do {
            let manifestData = try Data(contentsOf: manifestURL)
            manifest = try decoder.decode(GuestSandboxBackupManifest.self, from: manifestData)
        } catch {
            throw GuestSandboxBackupError.invalidArchive("Malformed backup-manifest.json.")
        }

        guard manifest.formatVersion == GuestSandboxBackupManifest.currentFormatVersion else {
            throw GuestSandboxBackupError.unsupportedFormatVersion(manifest.formatVersion)
        }
        guard manifest.bundleID.caseInsensitiveCompare(expectedBundleID) == .orderedSame else {
            throw GuestSandboxBackupError.bundleIDMismatch(
                expected: expectedBundleID,
                actual: manifest.bundleID
            )
        }
        guard manifest.fileCount == manifest.files.count else {
            throw GuestSandboxBackupError.fileCountMismatch(
                expected: manifest.fileCount,
                actual: manifest.files.count
            )
        }
        return manifest
    }

    // MARK: - Exclusion Rules, Checksum Verification & Atomic Directory Swap

    /// Returns true when a sandbox-relative path (`Documents/...` or `Library/...`) is
    /// ephemeral (`Caches` or `tmp`) and must be excluded from `.klyxappbackup` archives.
    nonisolated static func shouldExcludeRelativePath(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/").map { String($0) }
        guard let root = components.first, allowedTopLevelDirectories.contains(root) else {
            return true
        }
        for (idx, component) in components.enumerated() {
            let lower = component.lowercased()
            if lower == "tmp" {
                return true
            }
            if lower == "caches" && (idx == 0 || idx == 1) {
                return true
            }
        }
        return false
    }

    nonisolated private static func collectAndStageFiles(
        in directory: URL,
        relativePrefix: String,
        into stageRoot: URL,
        records: inout [GuestSandboxBackupFileRecord]
    ) throws {
        let fm = FileManager.default
        let items = try fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        )

        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let relPath = "\(relativePrefix)/\(item.lastPathComponent)"
            if shouldExcludeRelativePath(relPath) {
                continue
            }
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                continue
            }
            if values.isDirectory == true {
                let stagedFolder = stageRoot.appendingPathComponent(relPath, isDirectory: true)
                try fm.createDirectory(at: stagedFolder, withIntermediateDirectories: true)
                try collectAndStageFiles(
                    in: item,
                    relativePrefix: relPath,
                    into: stageRoot,
                    records: &records
                )
            } else if values.isRegularFile == true {
                let stagedFile = stageRoot.appendingPathComponent(relPath)
                try fm.createDirectory(at: stagedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                let digest = try copyAndSHA256(from: item, to: stagedFile)
                records.append(GuestSandboxBackupFileRecord(
                    relativePath: relPath,
                    sizeBytes: digest.sizeBytes,
                    sha256Hex: digest.sha256Hex
                ))
            }
        }
    }

    nonisolated private static func verifyExtractedTreeMatchesManifest(
        unpackedDir: URL,
        manifest: GuestSandboxBackupManifest
    ) throws {
        var expectedByPath: [String: GuestSandboxBackupFileRecord] = [:]
        for record in manifest.files {
            guard isSafeBackupRelativePath(record.relativePath),
                  !shouldExcludeRelativePath(record.relativePath) else {
                throw GuestSandboxBackupError.unexpectedEntry(record.relativePath)
            }
            guard expectedByPath.updateValue(record, forKey: record.relativePath) == nil else {
                throw GuestSandboxBackupError.invalidArchive("Duplicate manifest entry: \(record.relativePath)")
            }
        }

        let actualFiles = try enumerateRegularFiles(under: unpackedDir)
        for relative in actualFiles {
            if relative == manifestFileName { continue }
            guard expectedByPath[relative] != nil else {
                throw GuestSandboxBackupError.unexpectedEntry(relative)
            }
        }

        let nonManifestFiles = actualFiles.filter { $0 != manifestFileName }
        guard nonManifestFiles.count == manifest.fileCount else {
            throw GuestSandboxBackupError.fileCountMismatch(
                expected: manifest.fileCount,
                actual: nonManifestFiles.count
            )
        }

        for record in manifest.files {
            let fileURL = unpackedDir.appendingPathComponent(record.relativePath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                throw GuestSandboxBackupError.missingExpectedFile(record.relativePath)
            }
            let actual = try sha256AndSize(of: fileURL)
            guard actual.sha256Hex.caseInsensitiveCompare(record.sha256Hex) == .orderedSame else {
                throw GuestSandboxBackupError.checksumMismatch(
                    path: record.relativePath,
                    expected: record.sha256Hex,
                    actual: actual.sha256Hex
                )
            }
            guard actual.sizeBytes == record.sizeBytes else {
                throw GuestSandboxBackupError.checksumMismatch(
                    path: record.relativePath,
                    expected: "\(record.sha256Hex) (\(record.sizeBytes)B)",
                    actual: "\(actual.sha256Hex) (\(actual.sizeBytes)B)"
                )
            }
        }
    }

    nonisolated private static func swapSandboxDirectories(
        from unpackedDir: URL,
        into sandboxRoot: URL,
        rollbackRoot: URL
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: sandboxRoot, withIntermediateDirectories: true)
        let rollbackDir = rollbackRoot.appendingPathComponent("rollback", isDirectory: true)
        try fm.createDirectory(at: rollbackDir, withIntermediateDirectories: true)

        var backedUpNames: [String] = []
        do {
            for name in ["Documents", "Library"] {
                let targetDir = sandboxRoot.appendingPathComponent(name, isDirectory: true)
                let backupDir = rollbackDir.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: targetDir.path) {
                    try fm.moveItem(at: targetDir, to: backupDir)
                    backedUpNames.append(name)
                }

                let incomingDir = unpackedDir.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: incomingDir.path) {
                    try fm.moveItem(at: incomingDir, to: targetDir)
                } else {
                    try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
                }
            }
            let cleanCaches = sandboxRoot.appendingPathComponent("Library/Caches", isDirectory: true)
            try? fm.createDirectory(at: cleanCaches, withIntermediateDirectories: true)
        } catch {
            for name in ["Documents", "Library"] {
                let targetDir = sandboxRoot.appendingPathComponent(name, isDirectory: true)
                let backupDir = rollbackDir.appendingPathComponent(name, isDirectory: true)
                try? fm.removeItem(at: targetDir)
                if backedUpNames.contains(name), fm.fileExists(atPath: backupDir.path) {
                    try? fm.moveItem(at: backupDir, to: targetDir)
                }
            }
            throw GuestSandboxBackupError.archiveFailed(error.localizedDescription)
        }
    }

    nonisolated private static func enumerateRegularFiles(under root: URL) throws -> [String] {
        let fm = FileManager.default
        let standardizedRoot = root.resolvingSymlinksInPath().path
        var found: [String] = []
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
            options: []
        ) else {
            return []
        }

        while let item = enumerator.nextObject() as? URL {
            let resolvedPath = item.resolvingSymlinksInPath().path
            let relative: String
            if resolvedPath.hasPrefix(standardizedRoot + "/") {
                relative = String(resolvedPath.dropFirst(standardizedRoot.count + 1))
            } else {
                let rawPath = item.path
                let rawBase = root.path
                relative = rawPath.hasPrefix(rawBase + "/")
                    ? String(rawPath.dropFirst(rawBase.count + 1))
                    : item.lastPathComponent
            }

            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                throw GuestSandboxBackupError.unexpectedEntry(relative)
            }
            if values.isDirectory == true {
                if relative != "Documents" && relative != "Library"
                    && !relative.hasPrefix("Documents/") && !relative.hasPrefix("Library/") {
                    throw GuestSandboxBackupError.unexpectedEntry(relative)
                }
                continue
            }
            if values.isRegularFile == true {
                found.append(relative)
            }
        }
        return found.sorted()
    }
}

// MARK: - Path Validation & Streaming SHA-256

extension GuestSandboxBackupService {

    nonisolated static func isSafeBackupRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else {
            return false
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2 else { return false }
        for part in parts {
            if part.isEmpty || part == "." || part == ".." {
                return false
            }
        }
        return allowedTopLevelDirectories.contains(String(parts[0]))
    }

    nonisolated static func copyAndSHA256(
        from source: URL,
        to destination: URL
    ) throws -> (sha256Hex: String, sizeBytes: Int64) {
        let fm = FileManager.default
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw GuestSandboxBackupError.archiveFailed("Could not stage \(source.lastPathComponent).")
        }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }

        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            total += Int64(chunk.count)
            try output.write(contentsOf: chunk)
            hasher.update(data: chunk)
        }
        try output.synchronize()
        let hex = Data(hasher.finalize()).map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    nonisolated static func sha256AndSize(of fileURL: URL) throws -> (sha256Hex: String, sizeBytes: Int64) {
        let input = try FileHandle(forReadingFrom: fileURL)
        defer { try? input.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while let chunk = try input.read(upToCount: 256 * 1024), !chunk.isEmpty {
            total += Int64(chunk.count)
            hasher.update(data: chunk)
        }
        let hex = Data(hasher.finalize()).map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }

    nonisolated static func sanitizeFileComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let joined = String(cleaned).trimmingCharacters(in: CharacterSet(charactersIn: "._"))
        return joined.isEmpty ? "guest-app" : joined
    }
}
