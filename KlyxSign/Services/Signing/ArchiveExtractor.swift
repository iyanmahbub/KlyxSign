//
//  ArchiveExtractor.swift
//  KlyxSign/Services/Signing
//
//  First-party archive engine for `.ipa` / `.zip` packages (backed by hardened
//  C11 `KlyxZip`) and Debian `.deb` tweak archives (`!<arch>\n` + `data.tar`
//  compressed with gzip, xz/lzma via Apple `Compression`, or Zstandard via
//  `ZstandardDecoder`).
//

import Compression
import Foundation

enum ArchiveExtractor {

    private static let arGlobalMagic = Data("!<arch>\n".utf8)
    private static let maxExtractedBytes = 512 * 1024 * 1024

    // MARK: - ZIP & IPA Operations

    static func extractZip(at archiveURL: URL, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(
            at: destinationURL,
            withIntermediateDirectories: true
        )
        var errBuf = [CChar](repeating: 0, count: 512)
        let rc = archiveURL.path.withCString { zipPath in
            destinationURL.path.withCString { destPath in
                klyx_zip_extract(zipPath, destPath, nil, nil, &errBuf, errBuf.count)
            }
        }
        guard rc == 0 else {
            let reason = String(cString: errBuf)
            throw KlyxSigningError.archiveFailed(reason.isEmpty ? "ZIP extraction failed." : reason)
        }
    }

    static func createZip(from sourceDirectoryURL: URL, to archiveURL: URL, compressionLevel: Int32 = 6) throws {
        let parent = archiveURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: archiveURL.path) {
            try? FileManager.default.removeItem(at: archiveURL)
        }
        var errBuf = [CChar](repeating: 0, count: 512)
        let rc = sourceDirectoryURL.path.withCString { srcPath in
            archiveURL.path.withCString { outPath in
                klyx_zip_create(srcPath, outPath, compressionLevel, nil, nil, &errBuf, errBuf.count)
            }
        }
        guard rc == 0 else {
            let reason = String(cString: errBuf)
            throw KlyxSigningError.archiveFailed(reason.isEmpty ? "ZIP creation failed." : reason)
        }
    }

    static func extractIPA(at ipaURL: URL, to workDirectoryURL: URL) throws -> URL {
        try extractZip(at: ipaURL, to: workDirectoryURL)
        let payloadDir = workDirectoryURL.appendingPathComponent("Payload", isDirectory: true)
        let entries = (try? FileManager.default.contentsOfDirectory(
            at: payloadDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        guard let appBundle = entries.first(where: { $0.pathExtension.lowercased() == "app" }) else {
            throw KlyxSigningError.archiveFailed("IPA archive contains no Payload/*.app bundle.")
        }
        return appBundle
    }

    // MARK: - Debian `.deb` (`!<arch>\n`) Extraction

    static func extractDeb(at debURL: URL, to destinationURL: URL) throws {
        let debData = try Data(contentsOf: debURL, options: [.mappedIfSafe])
        try extractDeb(data: debData, to: destinationURL)
    }

    static func extractDeb(data debData: Data, to destinationURL: URL) throws {
        guard debData.count >= 8, debData.prefix(8) == arGlobalMagic else {
            throw KlyxSigningError.archiveFailed("Not a valid Debian !<arch> package.")
        }

        var cursor = 8
        var foundDataTar: (name: String, payload: Data)?

        while cursor + 60 <= debData.count {
            let headerSlice = debData[cursor..<(cursor + 60)]
            let magicBytes = debData[(cursor + 58)..<(cursor + 60)]
            guard magicBytes.elementsEqual([0x60, 0x0A]) else {
                throw KlyxSigningError.archiveFailed("Malformed ar member header magic.")
            }

            let rawNameField = String(
                data: Data(headerSlice.prefix(16)),
                encoding: .utf8
            )?.trimmingCharacters(in: .whitespaces) ?? ""
            let rawSizeField = String(
                data: Data(debData[(cursor + 48)..<(cursor + 58)]),
                encoding: .ascii
            )?.trimmingCharacters(in: .whitespaces) ?? ""

            guard let rawSize = Int(rawSizeField), rawSize >= 0 else {
                throw KlyxSigningError.archiveFailed("Invalid ar member size in .deb archive.")
            }
            cursor += 60
            guard cursor + rawSize <= debData.count else {
                throw KlyxSigningError.archiveFailed("Truncated ar member body in .deb archive.")
            }

            var memberName = rawNameField
            var payloadStart = cursor
            var payloadLength = rawSize

            if memberName.hasPrefix("#1/"),
               let extLen = Int(memberName.dropFirst(3)),
               extLen <= payloadLength {
                let nameData = debData[payloadStart..<(payloadStart + extLen)]
                let clean = Data(nameData.prefix { $0 != 0 })
                memberName = String(data: clean, encoding: .utf8) ?? memberName
                payloadStart += extLen
                payloadLength -= extLen
            } else if memberName.hasSuffix("/") {
                memberName.removeLast()
            }

            if memberName.hasPrefix("data.tar") {
                let memberBody = Data(debData[payloadStart..<(payloadStart + payloadLength)])
                foundDataTar = (memberName, memberBody)
                break
            }

            cursor += rawSize
            if (cursor & 1) != 0 {
                cursor += 1
            }
        }

        guard let dataMember = foundDataTar else {
            throw KlyxSigningError.archiveFailed("Debian archive contains no data.tar member.")
        }

        let tarBytes = try decompressDataTarMember(name: dataMember.name, payload: dataMember.payload)
        try extractTar(tarBytes, to: destinationURL)
    }

    static func collectTweakArtifacts(in directoryURL: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        var dylibs: [URL] = []
        for case let itemURL as URL in enumerator {
            let ext = itemURL.pathExtension.lowercased()
            if ext == "framework" {
                dylibs.append(itemURL)
                enumerator.skipDescendants()
            } else if ext == "dylib" {
                dylibs.append(itemURL)
            }
        }
        return dylibs.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    // MARK: - Stream Decompression (`gz`, `xz`/`lzma`, `zst`, raw `tar`)

    private static func decompressDataTarMember(name: String, payload: Data) throws -> Data {
        let lower = name.lowercased()
        if lower == "data.tar" {
            return payload
        }
        if lower.hasSuffix(".zst") || lower.hasSuffix(".zstd") {
            return try ZstandardDecoder.decompress(payload)
        }
        if lower.hasSuffix(".gz") {
            let deflateBody = try stripGzipHeader(from: payload)
            return try appleStreamDecompress(deflateBody, algorithm: COMPRESSION_ZLIB)
        }
        if lower.hasSuffix(".xz") || lower.hasSuffix(".lzma") {
            return try appleStreamDecompress(payload, algorithm: COMPRESSION_LZMA)
        }
        throw KlyxSigningError.archiveFailed("Unsupported .deb compression format '\(name)'.")
    }

    private static func stripGzipHeader(from data: Data) throws -> Data {
        let bytes = Array(data)
        guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 0x08 else {
            throw KlyxSigningError.archiveFailed("Invalid gzip header in data.tar.gz.")
        }
        let flags = bytes[3]
        var pos = 10
        if (flags & 0x04) != 0 { // FEXTRA
            guard pos + 2 <= bytes.count else { throw KlyxSigningError.archiveFailed("Truncated gzip FEXTRA.") }
            let xlen = Int(bytes[pos]) | (Int(bytes[pos + 1]) << 8)
            pos += 2 + xlen
        }
        if (flags & 0x08) != 0 { // FNAME
            while pos < bytes.count && bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if (flags & 0x10) != 0 { // FCOMMENT
            while pos < bytes.count && bytes[pos] != 0 { pos += 1 }
            pos += 1
        }
        if (flags & 0x02) != 0 { // FHCRC
            pos += 2
        }
        guard pos + 8 <= bytes.count else {
            throw KlyxSigningError.archiveFailed("Truncated gzip stream trailer.")
        }
        return Data(bytes[pos..<(bytes.count - 8)])
    }

    private static func appleStreamDecompress(
        _ compressed: Data,
        algorithm: compression_algorithm
    ) throws -> Data {
        if compressed.isEmpty { return Data() }
        let dummyDst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let dummySrc = UnsafePointer<UInt8>(dummyDst)
        defer { dummyDst.deallocate() }

        var stream = compression_stream(
            dst_ptr: dummyDst,
            dst_size: 0,
            src_ptr: dummySrc,
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, algorithm)
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw KlyxSigningError.archiveFailed("compression_stream_init failed.")
        }
        defer { compression_stream_destroy(&stream) }

        let chunkSize = 64 * 1024
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var output = Data()

        try compressed.withUnsafeBytes { srcRaw in
            guard let srcBase = srcRaw.bindMemory(to: UInt8.self).baseAddress else { return }
            stream.src_ptr = srcBase
            stream.src_size = compressed.count

            while true {
                let status: compression_status = chunk.withUnsafeMutableBufferPointer { dstBuf in
                    guard let dstBase = dstBuf.baseAddress else { return COMPRESSION_STATUS_ERROR }
                    stream.dst_ptr = dstBase
                    stream.dst_size = chunkSize
                    return compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                }
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    guard output.count + produced <= maxExtractedBytes else {
                        throw KlyxSigningError.archiveFailed("Decompressed tar exceeds 512 MiB safety cap.")
                    }
                    output.append(contentsOf: chunk.prefix(produced))
                }
                if status == COMPRESSION_STATUS_END {
                    break
                }
                if status != COMPRESSION_STATUS_OK {
                    throw KlyxSigningError.archiveFailed("Apple Compression stream decode failed.")
                }
            }
        }
        return output
    }

    // MARK: - Hardened POSIX `ustar` / `GNU LongLink` / `pax` Tar Extractor

    private static func extractTar(_ tarData: Data, to destinationURL: URL) throws {
        try FileManager.default.createDirectory(at: destinationURL, withIntermediateDirectories: true)
        let bytes = Array(tarData)
        var offset = 0
        var pendingLongName: String?
        var totalWritten = 0

        while offset + 512 <= bytes.count {
            let block = bytes[offset..<(offset + 512)]
            offset += 512

            if block.allSatisfy({ $0 == 0 }) {
                continue
            }

            let entrySize = parseTarSize(Array(block[(block.startIndex + 124)..<(block.startIndex + 136)]))
            let typeFlag = block[block.startIndex + 156]
            let modeBits = parseOctal(Array(block[(block.startIndex + 100)..<(block.startIndex + 108)]))
            let namePart = readNullTerminatedUTF8(block, start: 0, length: 100)
            let prefixPart = readNullTerminatedUTF8(block, start: 345, length: 155)

            guard entrySize >= 0, offset + entrySize <= bytes.count else {
                throw KlyxSigningError.archiveFailed("Truncated tar member payload.")
            }
            let payloadRange = offset..<(offset + entrySize)
            let alignedAdvance = (entrySize + 511) & ~511
            guard offset + alignedAdvance <= bytes.count else {
                throw KlyxSigningError.archiveFailed("Truncated tar 512-byte padding.")
            }
            offset += alignedAdvance

            // GNU LongLink ('L' == 0x4C) or PAX Extended Header ('x' == 0x78)
            if typeFlag == 0x4C {
                let rawName = Data(bytes[payloadRange].prefix { $0 != 0 })
                pendingLongName = String(data: rawName, encoding: .utf8)
                continue
            }
            if typeFlag == 0x78 {
                if let paxPath = parsePaxPath(Data(bytes[payloadRange])) {
                    pendingLongName = paxPath
                }
                continue
            }
            if typeFlag == 0x67 { // Global pax header ('g')
                continue
            }

            let combinedPath: String
            if let overrideName = pendingLongName {
                combinedPath = overrideName
                pendingLongName = nil
            } else if !prefixPart.isEmpty {
                combinedPath = "\(prefixPart)/\(namePart)"
            } else {
                combinedPath = namePart
            }

            let sanitizedRel = try sanitizeRelativeTarPath(combinedPath)
            if sanitizedRel.isEmpty {
                continue
            }

            // Reject symbolic links ('2' == 0x32) and hard links ('1' == 0x31)
            if typeFlag == 0x32 || typeFlag == 0x31 {
                throw KlyxSigningError.archiveFailed("Tar symlinks and hardlinks are prohibited ('\(sanitizedRel)').")
            }

            let targetURL = destinationURL.appendingPathComponent(sanitizedRel)
            if typeFlag == 0x35 || combinedPath.hasSuffix("/") {
                try FileManager.default.createDirectory(at: targetURL, withIntermediateDirectories: true)
            } else if typeFlag == 0 || typeFlag == 0x30 {
                guard totalWritten + entrySize <= maxExtractedBytes else {
                    throw KlyxSigningError.archiveFailed("Tar extraction exceeded 512 MiB limit.")
                }
                totalWritten += entrySize
                try FileManager.default.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try Data(bytes[payloadRange]).write(to: targetURL, options: [.atomic])
                let posixPerms = (modeBits & 0o111) != 0 ? 0o755 : 0o644
                try? FileManager.default.setAttributes(
                    [.posixPermissions: Int(posixPerms)],
                    ofItemAtPath: targetURL.path
                )
            }
        }
    }

    private static func sanitizeRelativeTarPath(_ raw: String) throws -> String {
        if raw.contains("\\") {
            throw KlyxSigningError.archiveFailed("Backslash path separator rejected in tar archive.")
        }
        var trimmed = raw
        while trimmed.hasPrefix("./") {
            trimmed.removeFirst(2)
        }
        while trimmed.hasPrefix("/") {
            trimmed.removeFirst()
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if trimmed.isEmpty || trimmed == "." {
            return ""
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        var clean: [String] = []
        for seg in segments {
            if seg.isEmpty || seg == "." { continue }
            if seg == ".." {
                throw KlyxSigningError.archiveFailed("Parent traversal ('..') rejected in tar archive.")
            }
            clean.append(String(seg))
        }
        return clean.joined(separator: "/")
    }

    private static func readNullTerminatedUTF8(
        _ block: ArraySlice<UInt8>,
        start: Int,
        length: Int
    ) -> String {
        let base = block.startIndex + start
        let slice = block[base..<(base + length)].prefix { $0 != 0 }
        return String(data: Data(slice), encoding: .utf8) ?? ""
    }

    private static func parseOctal(_ field: [UInt8]) -> Int {
        let ascii = String(bytes: field.prefix { $0 != 0 }, encoding: .ascii)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return Int(ascii, radix: 8) ?? 0
    }

    private static func parseTarSize(_ field: [UInt8]) -> Int {
        if let first = field.first, (first & 0x80) != 0 {
            // Base-256 GNU tar big-endian size extension
            var acc: UInt64 = UInt64(first & 0x7F)
            for byte in field.dropFirst() {
                acc = (acc << 8) | UInt64(byte)
            }
            return acc > UInt64(Int.max) ? -1 : Int(acc)
        }
        return parseOctal(field)
    }

    private static func parsePaxPath(_ data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            guard let spaceIdx = line.firstIndex(of: " ") else { continue }
            let kvPart = line[line.index(after: spaceIdx)...]
            if kvPart.hasPrefix("path=") {
                return String(kvPart.dropFirst(5))
            }
        }
        return nil
    }
}
