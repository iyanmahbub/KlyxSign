//
//  MachOInspector.swift
//  KlyxSign/Services
//
//  Pure Foundation Mach-O inspector for Pre-Flight IPA Audit.
//
//  Reads thin (32/64-bit, little/big endian) and universal fat (32/64-bit) binaries
//  to extract:
//    * CPU architecture slices (e.g. arm64, arm64e, x86_64)
//    * FairPlay encryption status (LC_ENCRYPTION_INFO / LC_ENCRYPTION_INFO_64 cryptid != 0)
//    * Embedded code-signature XML entitlements (com.apple.security.application-groups)
//
//  Bounds-checked on untrusted IPA inputs; never calls into C signing engines.
//

import Foundation
import KlyxShared

struct MachOInspectionResult: Equatable {
    var architectures: [String]
    var isEncrypted: Bool
    var cryptIDs: [UInt32]
    var embeddedAppGroups: [String]
}

struct MachOThinningResult: Equatable {
    var data: Data
    var removedArchitectures: [String]
    var changed: Bool
}

enum MachOInspector {
    private static let mhMagic: UInt32 = 0xfeed_face
    private static let mhMagic64: UInt32 = 0xfeed_facf
    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf

    private static let lcCodeSignature: UInt32 = 0x1d
    private static let lcEncryptionInfo: UInt32 = 0x21
    private static let lcEncryptionInfo64: UInt32 = 0x2c

    private static let csMagicEmbeddedSignature: UInt32 = 0xfade_0cc0
    private static let csMagicEmbeddedEntitlements: UInt32 = 0xfade_7171

    private static let maxFatSlices: UInt32 = 32
    private static let maxLoadCommands: UInt32 = 4096
    private static let maxSuperBlobEntries: UInt32 = 64

    static func inspect(url: URL) throws -> MachOInspectionResult {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return inspect(data: data)
    }

    static func inspect(data: Data) -> MachOInspectionResult {
        guard data.count >= 8 else {
            return MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }
        let magicBE = readUInt32BE(from: data, at: 0)
        if magicBE == fatMagic {
            return inspectFat(data: data, is64BitFat: false)
        }
        if magicBE == fatMagic64 {
            return inspectFat(data: data, is64BitFat: true)
        }
        return inspectSingleSlice(data: data, sliceOffset: 0, sliceSize: data.count)
    }

    /// Distinguishes malformed Mach-O headers from ordinary resources which are
    /// expected in a bundle. Used by thinning to fail closed on a recognized but
    /// unreadable binary instead of silently preserving it.
    static func hasMachOHeaderMagic(_ data: Data) -> Bool {
        guard let bigEndian = readUInt32BE(from: data, at: 0),
              let littleEndian = readUInt32LE(from: data, at: 0) else { return false }
        return [mhMagic, mhMagic64, fatMagic, fatMagic64].contains(bigEndian)
            || [mhMagic, mhMagic64].contains(littleEndian)
            || [UInt32(0xbeba_feca), UInt32(0xbfba_feca)].contains(bigEndian)
    }

    /// Returns the selected thin slice. The original slice bytes are preserved, so
    /// Mach-O load-command offsets and the selected slice's code signature stay valid.
    /// Malformed fat tables fail closed instead of silently publishing a partial IPA.
    static func thin(data: Data,
                     retaining architecture: String,
                     path: String) throws -> MachOThinningResult {
        let allowedArchitectureCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !architecture.isEmpty, architecture.utf8.count <= 64,
              architecture.unicodeScalars.allSatisfy({ allowedArchitectureCharacters.contains($0) }) else {
            throw IPAThinningError.invalidArchitecture
        }
        guard data.count >= 8 else {
            throw IPAThinningError.architectureUnavailable(path: path, requested: architecture, found: [])
        }
        let magic = readUInt32BE(from: data, at: 0)
        guard magic == fatMagic || magic == fatMagic64 else {
            let result = inspectSingleSlice(data: data, sliceOffset: 0, sliceSize: data.count)
            guard result.architectures.contains(architecture) else {
                throw IPAThinningError.architectureUnavailable(
                    path: path,
                    requested: architecture,
                    found: result.architectures
                )
            }
            return MachOThinningResult(data: data, removedArchitectures: [], changed: false)
        }

        let is64BitFat = magic == fatMagic64
        guard let count = readUInt32BE(from: data, at: 4),
              count > 0, count <= maxFatSlices else {
            throw IPAThinningError.malformedUniversalBinary(path: path)
        }
        let entrySize = is64BitFat ? 32 : 20
        let tableEnd = 8 + Int(count) * entrySize
        guard tableEnd <= data.count else {
            throw IPAThinningError.malformedUniversalBinary(path: path)
        }

        var slices: [(architecture: String, range: Range<Int>)] = []
        for index in 0..<Int(count) {
            let entryOffset = 8 + index * entrySize
            let rawOffset: UInt64
            let rawSize: UInt64
            if is64BitFat {
                guard let offset = readUInt64BE(from: data, at: entryOffset + 8),
                      let size = readUInt64BE(from: data, at: entryOffset + 16) else {
                    throw IPAThinningError.malformedUniversalBinary(path: path)
                }
                rawOffset = offset
                rawSize = size
            } else {
                guard let offset = readUInt32BE(from: data, at: entryOffset + 8),
                      let size = readUInt32BE(from: data, at: entryOffset + 12) else {
                    throw IPAThinningError.malformedUniversalBinary(path: path)
                }
                rawOffset = UInt64(offset)
                rawSize = UInt64(size)
            }
            guard rawOffset <= UInt64(Int.max), rawSize <= UInt64(Int.max) else {
                throw IPAThinningError.malformedUniversalBinary(path: path)
            }
            let offset = Int(rawOffset)
            let size = Int(rawSize)
            guard offset >= tableEnd, size >= 28,
                  offset <= data.count, size <= data.count - offset else {
                throw IPAThinningError.malformedUniversalBinary(path: path)
            }
            let result = inspectSingleSlice(data: data, sliceOffset: offset, sliceSize: size)
            guard let name = result.architectures.first, result.architectures.count == 1 else {
                throw IPAThinningError.malformedUniversalBinary(path: path)
            }
            slices.append((name, offset..<(offset + size)))
        }

        let orderedRanges = slices.map { $0.range }.sorted { $0.lowerBound < $1.lowerBound }
        for index in 1..<orderedRanges.count where orderedRanges[index - 1].overlaps(orderedRanges[index]) {
            throw IPAThinningError.malformedUniversalBinary(path: path)
        }

        let matches = slices.filter { $0.architecture == architecture }
        guard matches.count == 1, let selected = matches.first else {
            throw IPAThinningError.architectureUnavailable(
                path: path,
                requested: architecture,
                found: Array(Set(slices.map { $0.architecture })).sorted()
            )
        }
        let removed = Array(Set(slices.map { $0.architecture }.filter { $0 != architecture })).sorted()
        return MachOThinningResult(
            data: data.subdata(in: selected.range),
            removedArchitectures: removed,
            changed: true
        )
    }

    // MARK: - Fat container

    private static func inspectFat(data: Data, is64BitFat: Bool) -> MachOInspectionResult {
        guard let sliceCount = readUInt32BE(from: data, at: 4),
              sliceCount > 0, sliceCount <= maxFatSlices else {
            return MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }
        let entrySize = is64BitFat ? 32 : 20
        let tableEnd = 8 + Int(sliceCount) * entrySize
        guard tableEnd <= data.count else {
            return MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }

        var architectures: [String] = []
        var cryptIDs: [UInt32] = []
        var appGroups = Set<String>()

        for index in 0..<Int(sliceCount) {
            let entryOffset = 8 + index * entrySize
            let sliceOffset: Int
            let sliceSize: Int
            if is64BitFat {
                guard let rawOffset = readUInt64BE(from: data, at: entryOffset + 8),
                      let rawSize = readUInt64BE(from: data, at: entryOffset + 16),
                      rawOffset <= UInt64(Int.max), rawSize <= UInt64(Int.max) else { continue }
                sliceOffset = Int(rawOffset)
                sliceSize = Int(rawSize)
            } else {
                guard let rawOffset = readUInt32BE(from: data, at: entryOffset + 8),
                      let rawSize = readUInt32BE(from: data, at: entryOffset + 12) else { continue }
                sliceOffset = Int(rawOffset)
                sliceSize = Int(rawSize)
            }
            guard sliceSize >= 28,
                  sliceOffset <= data.count,
                  sliceSize <= data.count - sliceOffset else { continue }
            let sliceResult = inspectSingleSlice(data: data, sliceOffset: sliceOffset, sliceSize: sliceSize)
            for arch in sliceResult.architectures where !architectures.contains(arch) {
                architectures.append(arch)
            }
            for cryptID in sliceResult.cryptIDs where !cryptIDs.contains(cryptID) {
                cryptIDs.append(cryptID)
            }
            appGroups.formUnion(sliceResult.embeddedAppGroups)
        }

        return MachOInspectionResult(
            architectures: architectures,
            isEncrypted: !cryptIDs.isEmpty,
            cryptIDs: cryptIDs.sorted(),
            embeddedAppGroups: appGroups.sorted()
        )
    }

    // MARK: - Thin slice

    private static func inspectSingleSlice(data: Data, sliceOffset: Int, sliceSize: Int) -> MachOInspectionResult {
        guard let header = parseHeader(data: data, sliceOffset: sliceOffset, sliceSize: sliceSize) else {
            return MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }
        let arch = architectureName(cpuType: header.cpuType, cpuSubtype: header.cpuSubtype)
        let commandsStart = sliceOffset + header.headerSize
        let commandsEnd = commandsStart + header.sizeOfCommands
        guard commandsEnd <= sliceOffset + sliceSize else {
            return MachOInspectionResult(architectures: [arch], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }

        var cursor = commandsStart
        var cryptIDs: [UInt32] = []
        var appGroups = Set<String>()
        let commandLimit = min(header.commandCount, maxLoadCommands)

        for _ in 0..<commandLimit {
            guard cursor + 8 <= commandsEnd,
                  let cmd = readUInt32(from: data, at: cursor, bigEndian: header.bigEndian),
                  let cmdSize = readUInt32(from: data, at: cursor + 4, bigEndian: header.bigEndian),
                  cmdSize >= 8, cursor + Int(cmdSize) <= commandsEnd else {
                break
            }
            if cmd == lcEncryptionInfo || cmd == lcEncryptionInfo64 {
                if cmdSize >= 20,
                   let cryptID = readUInt32(from: data, at: cursor + 16, bigEndian: header.bigEndian),
                   cryptID != 0, !cryptIDs.contains(cryptID) {
                    cryptIDs.append(cryptID)
                }
            } else if cmd == lcCodeSignature, cmdSize >= 16 {
                if let sigOffset = readUInt32(from: data, at: cursor + 8, bigEndian: header.bigEndian),
                   let sigSize = readUInt32(from: data, at: cursor + 12, bigEndian: header.bigEndian) {
                    let groups = extractEmbeddedAppGroups(
                        from: data,
                        signatureStart: sliceOffset + Int(sigOffset),
                        signatureSize: Int(sigSize),
                        sliceEnd: sliceOffset + sliceSize
                    )
                    appGroups.formUnion(groups)
                }
            }
            cursor += Int(cmdSize)
        }

        return MachOInspectionResult(
            architectures: [arch],
            isEncrypted: !cryptIDs.isEmpty,
            cryptIDs: cryptIDs.sorted(),
            embeddedAppGroups: appGroups.sorted()
        )
    }

    private struct SliceHeader {
        let headerSize: Int
        let bigEndian: Bool
        let cpuType: UInt32
        let cpuSubtype: UInt32
        let commandCount: UInt32
        let sizeOfCommands: Int
    }

    private static func parseHeader(data: Data, sliceOffset: Int, sliceSize: Int) -> SliceHeader? {
        guard sliceSize >= 28, sliceOffset + 28 <= data.count else { return nil }
        let magicLE = readUInt32LE(from: data, at: sliceOffset)
        let magicBE = readUInt32BE(from: data, at: sliceOffset)

        let headerSize: Int
        let bigEndian: Bool
        if magicLE == mhMagic64 {
            headerSize = 32
            bigEndian = false
        } else if magicLE == mhMagic {
            headerSize = 28
            bigEndian = false
        } else if magicBE == mhMagic64 {
            headerSize = 32
            bigEndian = true
        } else if magicBE == mhMagic {
            headerSize = 28
            bigEndian = true
        } else {
            return nil
        }

        guard sliceSize >= headerSize, sliceOffset + headerSize <= data.count,
              let cpuType = readUInt32(from: data, at: sliceOffset + 4, bigEndian: bigEndian),
              let cpuSubtype = readUInt32(from: data, at: sliceOffset + 8, bigEndian: bigEndian),
              let commandCount = readUInt32(from: data, at: sliceOffset + 16, bigEndian: bigEndian),
              let sizeOfCommands = readUInt32(from: data, at: sliceOffset + 20, bigEndian: bigEndian) else {
            return nil
        }

        return SliceHeader(
            headerSize: headerSize,
            bigEndian: bigEndian,
            cpuType: cpuType,
            cpuSubtype: cpuSubtype,
            commandCount: commandCount,
            sizeOfCommands: Int(sizeOfCommands)
        )
    }

    // MARK: - Embedded code signature entitlements

    private static func extractEmbeddedAppGroups(from data: Data,
                                                 signatureStart: Int,
                                                 signatureSize: Int,
                                                 sliceEnd: Int) -> [String] {
        guard signatureStart >= 0, signatureSize >= 12,
              signatureStart + signatureSize <= sliceEnd,
              signatureStart + signatureSize <= data.count,
              readUInt32BE(from: data, at: signatureStart) == csMagicEmbeddedSignature,
              let blobCount = readUInt32BE(from: data, at: signatureStart + 8),
              blobCount > 0, blobCount <= maxSuperBlobEntries else {
            return []
        }

        let signatureEnd = signatureStart + signatureSize
        for index in 0..<Int(blobCount) {
            let entryOffset = signatureStart + 12 + index * 8
            guard entryOffset + 8 <= signatureEnd,
                  let relOffset = readUInt32BE(from: data, at: entryOffset + 4) else { break }
            let blobStart = signatureStart + Int(relOffset)
            guard blobStart >= signatureStart, blobStart + 8 <= signatureEnd,
                  readUInt32BE(from: data, at: blobStart) == csMagicEmbeddedEntitlements,
                  let blobLength = readUInt32BE(from: data, at: blobStart + 4),
                  blobLength > 8, blobStart + Int(blobLength) <= signatureEnd else {
                continue
            }
            let xmlStart = data.startIndex + blobStart + 8
            let xmlEnd = data.startIndex + blobStart + Int(blobLength)
            let xmlData = data.subdata(in: xmlStart..<xmlEnd)
            if let plist = try? PropertyListSerialization.propertyList(from: xmlData, format: nil) as? [String: Any],
               let groups = plist["com.apple.security.application-groups"] as? [String] {
                return groups
            }
        }
        return []
    }

    // MARK: - Architecture names & safe byte readers

    static func architectureName(cpuType: UInt32, cpuSubtype: UInt32) -> String {
        let maskedSubtype = cpuSubtype & 0x00ff_ffff
        switch cpuType {
        case 0x0100_000c: // CPU_TYPE_ARM64
            return maskedSubtype == 2 ? "arm64e" : "arm64"
        case 0x0200_000c: // CPU_TYPE_ARM64_32
            return "arm64_32"
        case 12: // CPU_TYPE_ARM
            switch maskedSubtype {
            case 9: return "armv7"
            case 11: return "armv7s"
            case 12: return "armv7k"
            default: return "arm"
            }
        case 0x0100_0007: // CPU_TYPE_X86_64
            return "x86_64"
        case 7: // CPU_TYPE_X86
            return "i386"
        default:
            return String(format: "cpu-0x%x", cpuType)
        }
    }

    private static func readUInt32(from data: Data, at offset: Int, bigEndian: Bool) -> UInt32? {
        bigEndian ? readUInt32BE(from: data, at: offset) : readUInt32LE(from: data, at: offset)
    }

    private static func readUInt32LE(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        let byte0 = UInt32(data[start])
        let byte1 = UInt32(data[start + 1]) << 8
        let byte2 = UInt32(data[start + 2]) << 16
        let byte3 = UInt32(data[start + 3]) << 24
        return byte0 | byte1 | byte2 | byte3
    }

    private static func readUInt32BE(from data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let start = data.startIndex + offset
        let byte0 = UInt32(data[start]) << 24
        let byte1 = UInt32(data[start + 1]) << 16
        let byte2 = UInt32(data[start + 2]) << 8
        let byte3 = UInt32(data[start + 3])
        return byte0 | byte1 | byte2 | byte3
    }

    private static func readUInt64BE(from data: Data, at offset: Int) -> UInt64? {
        guard let high = readUInt32BE(from: data, at: offset),
              let low = readUInt32BE(from: data, at: offset + 4) else { return nil }
        return (UInt64(high) << 32) | UInt64(low)
    }
}
