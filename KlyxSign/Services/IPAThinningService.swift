//
//  IPAThinningService.swift
//  KlyxSign/Services
//
//  Actor-isolated universal Mach-O thinning. It verifies the reviewed input hash,
//  writes only to a private extracted copy, removes invalidated bundle seals, and
//  validates the repacked IPA before publishing it to app-owned staging.
//

import Foundation
import KlyxShared

actor IPAThinningService: IPAThinningPort {

    private let fileManager = FileManager.default

    func thin(input: ReviewedIPA, retaining architecture: String) async throws -> IPAThinningReport {
        let allowedCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        guard !architecture.isEmpty, architecture.utf8.count <= 64,
              architecture.unicodeScalars.allSatisfy({ allowedCharacters.contains($0) }) else {
            throw IPAThinningError.invalidArchitecture
        }

        let work = KlyxPaths.work.appendingPathComponent("thin-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        let tree = work.appendingPathComponent("input", isDirectory: true)
        _ = try ArchiveSnapshot.extract(input.url, into: tree, expected: input.sha256)

        let binaries = try regularFiles(in: tree)
        var foundMachO = false
        var changedCount = 0
        var removed = Set<String>()

        for url in binaries {
            try Task.checkCancellation()
            let values = try url.resourceValues(forKeys: [.isRegularFileKey])
            guard values.isRegularFile == true else { continue }
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let inspection = MachOInspector.inspect(data: data)
            guard !inspection.architectures.isEmpty else {
                if MachOInspector.hasMachOHeaderMagic(data) {
                    throw IPAThinningError.malformedMachOBinary(path: relativePath(url, under: tree))
                }
                continue
            }
            foundMachO = true

            let thinned = try MachOInspector.thin(
                data: data,
                retaining: architecture,
                path: relativePath(url, under: tree)
            )
            guard thinned.changed else { continue }
            try thinned.data.write(to: url, options: [.atomic])
            changedCount += 1
            removed.formUnion(thinned.removedArchitectures)
        }

        guard foundMachO else { throw IPAThinningError.noMachOBinaries }
        if changedCount > 0 {
            try removeInvalidatedBundleSeals(in: tree)
        }

        let outputName = "KlyxSign-thin-\(architecture)-\(UUID().uuidString).ipa"
        let outputURL = KlyxPaths.stagedIPAs.appendingPathComponent(outputName)
        do {
            try ArchiveExtractor.createZip(from: tree, to: outputURL, compressionLevel: 6)
            let verificationTree = work.appendingPathComponent("verify", isDirectory: true)
            _ = try ArchiveSnapshot.extract(outputURL, into: verificationTree)
            try verifyArchitecture(architecture, in: verificationTree)
        } catch {
            try? fileManager.removeItem(at: outputURL)
            throw error
        }

        let inputBytes = fileSize(at: input.url)
        let outputBytes = fileSize(at: outputURL)
        return IPAThinningReport(
            outputURL: outputURL,
            architecture: architecture,
            changedBinaryCount: changedCount,
            removedArchitectures: removed.sorted(),
            inputBytes: inputBytes,
            outputBytes: outputBytes
        )
    }

    private func regularFiles(in root: URL) throws -> [URL] {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw IPAThinningError.noMachOBinaries
        }
        var files: [URL] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            if let isRegularFile = try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile,
               isRegularFile {
                files.append(url)
            }
        }
        return files
    }

    private func removeInvalidatedBundleSeals(in root: URL) throws {
        guard let enumerator = fileManager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else { return }

        var removals: [URL] = []
        var staleProfileURLs: [URL] = []
        for case let url as URL in enumerator {
            if url.lastPathComponent == "_CodeSignature" {
                removals.append(url)
                enumerator.skipDescendants()
            } else if url.lastPathComponent == "embedded.mobileprovision" {
                staleProfileURLs.append(url)
            }
        }
        for url in removals.sorted(by: { $0.path.count > $1.path.count }) {
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
        for url in staleProfileURLs {
            if fileManager.fileExists(atPath: url.path) {
                try fileManager.removeItem(at: url)
            }
        }
    }

    private func verifyArchitecture(_ architecture: String, in root: URL) throws {
        let files = try regularFiles(in: root)
        var foundMachO = false
        for url in files {
            try Task.checkCancellation()
            let data = try Data(contentsOf: url, options: [.mappedIfSafe])
            let architectures = MachOInspector.inspect(data: data).architectures
            guard !architectures.isEmpty else { continue }
            foundMachO = true
            guard architectures == [architecture] else {
                throw IPAThinningError.architectureUnavailable(
                    path: relativePath(url, under: root),
                    requested: architecture,
                    found: architectures
                )
            }
        }
        guard foundMachO else { throw IPAThinningError.noMachOBinaries }
    }

    private func relativePath(_ url: URL, under root: URL) -> String {
        let prefix = root.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : url.lastPathComponent
    }

    private func fileSize(at url: URL) -> Int64 {
        (try? fileManager.attributesOfItem(atPath: url.path)[.size]) as? Int64 ?? 0
    }
}
