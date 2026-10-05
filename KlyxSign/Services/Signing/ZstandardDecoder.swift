//
//  ZstandardDecoder.swift
//  KlyxSign/Services/Signing
//
//  First-party RFC 8878 Zstandard frame, literals, and sequence decompressor
//  for modern `.deb` (`data.tar.zst`) tweak packages on iOS 16.0+.
//

import Foundation

struct ZstdRepOffsets: Sendable {
    var first = 1
    var second = 4
    var third = 8
}

enum ZstandardDecoder {

    private static let frameMagic: UInt32 = 0xFD2F_B528
    private static let skippableMagicMask: UInt32 = 0xFFFF_FFF0
    private static let skippableMagicBase: UInt32 = 0x184D_2A50
    private static let maxUncompressedBytes = 512 * 1024 * 1024

    private struct FrameState {
        var huffman: ZstdHuffmanTable?
        var litLenTable: ZstdFSETable?
        var matchLenTable: ZstdFSETable?
        var offsetTable: ZstdFSETable?
        var repOffsets = ZstdRepOffsets()
    }

    private struct CompressedLiteralsHeader {
        let regen: Int
        let comp: Int
        let headerLen: Int
        let fourStreams: Bool
    }

    static func decompress(_ input: Data) throws -> Data {
        let bytes = Array(input)
        var cursor = 0
        var output: [UInt8] = []

        while cursor < bytes.count {
            guard cursor + 4 <= bytes.count else {
                throw KlyxSigningError.archiveFailed("Truncated Zstandard frame magic.")
            }
            let magic = readLE32(bytes, at: cursor)
            cursor += 4

            if (magic & skippableMagicMask) == skippableMagicBase {
                guard cursor + 4 <= bytes.count else {
                    throw KlyxSigningError.archiveFailed("Truncated Zstandard skippable frame.")
                }
                let skipLen = Int(readLE32(bytes, at: cursor))
                cursor += 4
                guard skipLen >= 0, cursor + skipLen <= bytes.count else {
                    throw KlyxSigningError.archiveFailed("Zstandard skippable frame exceeds archive.")
                }
                cursor += skipLen
                continue
            }

            guard magic == frameMagic else {
                throw KlyxSigningError.archiveFailed("Invalid Zstandard frame magic.")
            }

            let hasChecksum = try parseFrameHeader(bytes: bytes, cursor: &cursor, output: &output)
            var state = FrameState()
            var isLastBlock = false

            while !isLastBlock {
                guard cursor + 3 <= bytes.count else {
                    throw KlyxSigningError.archiveFailed("Truncated Zstandard block header.")
                }
                let header24 = Int(bytes[cursor])
                    | (Int(bytes[cursor + 1]) << 8)
                    | (Int(bytes[cursor + 2]) << 16)
                cursor += 3

                isLastBlock = (header24 & 1) != 0
                let blockType = (header24 >> 1) & 0x03
                let blockSize = header24 >> 3

                switch blockType {
                case 0: // Raw_Block
                    guard cursor + blockSize <= bytes.count else {
                        throw KlyxSigningError.archiveFailed("Truncated Zstandard raw block.")
                    }
                    try guardOutputGrowth(current: output.count, adding: blockSize)
                    output.append(contentsOf: bytes[cursor..<(cursor + blockSize)])
                    cursor += blockSize

                case 1: // RLE_Block
                    guard cursor < bytes.count else {
                        throw KlyxSigningError.archiveFailed("Truncated Zstandard RLE block.")
                    }
                    try guardOutputGrowth(current: output.count, adding: blockSize)
                    let repeatedByte = bytes[cursor]
                    cursor += 1
                    output.append(contentsOf: repeatElement(repeatedByte, count: blockSize))

                case 2: // Compressed_Block
                    guard cursor + blockSize <= bytes.count else {
                        throw KlyxSigningError.archiveFailed("Truncated Zstandard compressed block.")
                    }
                    let blockSlice = bytes[cursor..<(cursor + blockSize)]
                    cursor += blockSize
                    try decodeCompressedBlock(blockSlice, state: &state, output: &output)

                default:
                    throw KlyxSigningError.archiveFailed("Reserved Zstandard block type (3).")
                }
            }

            if hasChecksum {
                guard cursor + 4 <= bytes.count else {
                    throw KlyxSigningError.archiveFailed("Truncated Zstandard content checksum.")
                }
                cursor += 4
            }
        }
        return Data(output)
    }

    // MARK: - Frame Header

    private static func parseFrameHeader(
        bytes: [UInt8],
        cursor: inout Int,
        output: inout [UInt8]
    ) throws -> Bool {
        guard cursor < bytes.count else {
            throw KlyxSigningError.archiveFailed("Missing Zstandard frame descriptor.")
        }
        let descriptor = bytes[cursor]
        cursor += 1

        let dictFlag = Int(descriptor & 0x03)
        let hasChecksum = ((descriptor >> 2) & 0x01) != 0
        let singleSegment = ((descriptor >> 5) & 0x01) != 0
        let fcsFlag = Int((descriptor >> 6) & 0x03)

        if !singleSegment {
            guard cursor < bytes.count else {
                throw KlyxSigningError.archiveFailed("Missing Zstandard window descriptor.")
            }
            cursor += 1
        }

        let dictFieldSizes = [0, 1, 2, 4]
        let dictSize = dictFieldSizes[dictFlag]
        if dictSize > 0 {
            guard cursor + dictSize <= bytes.count else {
                throw KlyxSigningError.archiveFailed("Truncated Zstandard dictionary ID.")
            }
            var dictID: UInt32 = 0
            for idx in 0..<dictSize {
                dictID |= UInt32(bytes[cursor + idx]) << (idx * 8)
            }
            cursor += dictSize
            if dictID != 0 {
                throw KlyxSigningError.archiveFailed("External Zstandard dictionaries are unsupported.")
            }
        }

        let fcsSize: Int
        switch fcsFlag {
        case 0: fcsSize = singleSegment ? 1 : 0
        case 1: fcsSize = 2
        case 2: fcsSize = 4
        default: fcsSize = 8
        }

        if fcsSize > 0 {
            guard cursor + fcsSize <= bytes.count else {
                throw KlyxSigningError.archiveFailed("Truncated Zstandard frame content size.")
            }
            var contentSize: UInt64 = 0
            for idx in 0..<fcsSize {
                contentSize |= UInt64(bytes[cursor + idx]) << (idx * 8)
            }
            if fcsSize == 2 { contentSize += 256 }
            cursor += fcsSize
            if contentSize <= UInt64(maxUncompressedBytes) {
                output.reserveCapacity(min(Int(contentSize), 16 * 1024 * 1024))
            } else {
                throw KlyxSigningError.archiveFailed("Zstandard declared size exceeds 512 MiB limit.")
            }
        }
        return hasChecksum
    }

    // MARK: - Compressed Block

    private static func decodeCompressedBlock(
        _ block: ArraySlice<UInt8>,
        state: inout FrameState,
        output: inout [UInt8]
    ) throws {
        let (literals, litBytesRead) = try decodeLiteralsSection(from: block, state: &state)
        let seqSlice = block.dropFirst(litBytesRead)
        guard let firstSeqByte = seqSlice.first else {
            throw KlyxSigningError.archiveFailed("Missing Zstandard sequences header.")
        }

        if firstSeqByte == 0 {
            try guardOutputGrowth(current: output.count, adding: literals.count)
            output.append(contentsOf: literals)
            return
        }

        var seqCursor = seqSlice.startIndex
        let numSequences = try readSequenceCount(from: seqSlice, cursor: &seqCursor)
        guard seqCursor < seqSlice.endIndex else {
            throw KlyxSigningError.archiveFailed("Missing Zstandard symbol compression modes.")
        }
        let modes = seqSlice[seqCursor]
        seqCursor += 1

        let llTable = try resolveSequenceTable(
            mode: Int((modes >> 6) & 0x03),
            slice: seqSlice,
            cursor: &seqCursor,
            predefined: ZstdFSETable.predefinedLitLen,
            previous: &state.litLenTable,
            maxSymbol: 35,
            maxLog: 9
        )
        let ofTable = try resolveSequenceTable(
            mode: Int((modes >> 4) & 0x03),
            slice: seqSlice,
            cursor: &seqCursor,
            predefined: ZstdFSETable.predefinedOffset,
            previous: &state.offsetTable,
            maxSymbol: 31,
            maxLog: 8
        )
        let mlTable = try resolveSequenceTable(
            mode: Int((modes >> 2) & 0x03),
            slice: seqSlice,
            cursor: &seqCursor,
            predefined: ZstdFSETable.predefinedMatchLen,
            previous: &state.matchLenTable,
            maxSymbol: 52,
            maxLog: 9
        )

        let bitstreamSlice = seqSlice[seqCursor..<seqSlice.endIndex]
        try executeSequences(
            count: numSequences,
            bitstream: bitstreamSlice,
            literals: literals,
            llTable: llTable,
            ofTable: ofTable,
            mlTable: mlTable,
            repOffsets: &state.repOffsets,
            output: &output
        )
    }

    // MARK: - Literals Section

    private static func decodeLiteralsSection(
        from block: ArraySlice<UInt8>,
        state: inout FrameState
    ) throws -> (literals: [UInt8], bytesConsumed: Int) {
        guard let hByte = block.first else {
            throw KlyxSigningError.archiveFailed("Empty Zstandard literals header.")
        }
        let litType = Int(hByte & 0x03)
        let sizeFormat = Int((hByte >> 2) & 0x03)
        let base = block.startIndex

        if litType == 0 || litType == 1 {
            let regenSize: Int
            let headerLen: Int
            if sizeFormat == 0 || sizeFormat == 2 {
                regenSize = Int(hByte >> 3)
                headerLen = 1
            } else if sizeFormat == 1 {
                guard block.count >= 2 else { throw KlyxSigningError.archiveFailed("Short literal header.") }
                regenSize = Int(hByte >> 4) | (Int(block[base + 1]) << 4)
                headerLen = 2
            } else {
                guard block.count >= 3 else { throw KlyxSigningError.archiveFailed("Short literal header.") }
                regenSize = Int(hByte >> 4) | (Int(block[base + 1]) << 4) | (Int(block[base + 2]) << 12)
                headerLen = 3
            }

            if litType == 0 {
                guard block.count >= headerLen + regenSize else {
                    throw KlyxSigningError.archiveFailed("Truncated Zstandard raw literals.")
                }
                let raw = Array(block[(base + headerLen)..<(base + headerLen + regenSize)])
                return (raw, headerLen + regenSize)
            } else {
                guard block.count >= headerLen + 1 else {
                    throw KlyxSigningError.archiveFailed("Truncated Zstandard RLE literals.")
                }
                let repeated = [UInt8](repeating: block[base + headerLen], count: regenSize)
                return (repeated, headerLen + 1)
            }
        }

        let litHeader = try parseCompressedLiteralsHeader(
            block: block,
            sizeFormat: sizeFormat
        )
        let regenSize = litHeader.regen
        let compSize = litHeader.comp
        let headerLen = litHeader.headerLen
        let fourStreams = litHeader.fourStreams
        guard block.count >= headerLen + compSize else {
            throw KlyxSigningError.archiveFailed("Truncated Zstandard Huffman literals.")
        }
        var payload = block[(base + headerLen)..<(base + headerLen + compSize)]

        if litType == 2 {
            let (tree, treeBytes) = try ZstdHuffmanTable.decodeTreeDescription(from: payload)
            state.huffman = tree
            payload = payload.dropFirst(treeBytes)
        }
        guard let huffman = state.huffman else {
            throw KlyxSigningError.archiveFailed("Treeless Zstandard literals without prior Huffman table.")
        }

        if !fourStreams {
            let decoded = try huffman.decodeStream(from: payload, regeneratedCount: regenSize)
            return (decoded, headerLen + compSize)
        }
        let decoded = try decodeFourHuffmanStreams(payload: payload, regenSize: regenSize, huffman: huffman)
        return (decoded, headerLen + compSize)
    }

    private static func parseCompressedLiteralsHeader(
        block: ArraySlice<UInt8>,
        sizeFormat: Int
    ) throws -> CompressedLiteralsHeader {
        let base = block.startIndex
        switch sizeFormat {
        case 0, 1:
            guard block.count >= 3 else { throw KlyxSigningError.archiveFailed("Short Huffman header.") }
            let raw = (Int(block[base]) | (Int(block[base + 1]) << 8) | (Int(block[base + 2]) << 16)) >> 4
            return CompressedLiteralsHeader(
                regen: raw & 0x3FF,
                comp: (raw >> 10) & 0x3FF,
                headerLen: 3,
                fourStreams: sizeFormat == 1
            )
        case 2:
            guard block.count >= 4 else { throw KlyxSigningError.archiveFailed("Short Huffman header.") }
            let raw = (Int(block[base]) | (Int(block[base + 1]) << 8)
                | (Int(block[base + 2]) << 16) | (Int(block[base + 3]) << 24)) >> 4
            return CompressedLiteralsHeader(
                regen: raw & 0x3FFF,
                comp: (raw >> 14) & 0x3FFF,
                headerLen: 4,
                fourStreams: true
            )
        default:
            guard block.count >= 5 else { throw KlyxSigningError.archiveFailed("Short Huffman header.") }
            let raw: UInt64 = (UInt64(block[base])
                | (UInt64(block[base + 1]) << 8)
                | (UInt64(block[base + 2]) << 16)
                | (UInt64(block[base + 3]) << 24)
                | (UInt64(block[base + 4]) << 32)) >> 4
            return CompressedLiteralsHeader(
                regen: Int(raw & 0x3_FFFF),
                comp: Int((raw >> 18) & 0x3_FFFF),
                headerLen: 5,
                fourStreams: true
            )
        }
    }

    private static func decodeFourHuffmanStreams(
        payload: ArraySlice<UInt8>,
        regenSize: Int,
        huffman: ZstdHuffmanTable
    ) throws -> [UInt8] {
        guard payload.count >= 6 else {
            throw KlyxSigningError.archiveFailed("Missing 4-stream Huffman jump table.")
        }
        let base = payload.startIndex
        let len1 = Int(payload[base]) | (Int(payload[base + 1]) << 8)
        let len2 = Int(payload[base + 2]) | (Int(payload[base + 3]) << 8)
        let len3 = Int(payload[base + 4]) | (Int(payload[base + 5]) << 8)
        let totalAfterJump = payload.count - 6
        guard len1 + len2 + len3 <= totalAfterJump else {
            throw KlyxSigningError.archiveFailed("4-stream Huffman jump sizes exceed payload.")
        }
        let len4 = totalAfterJump - (len1 + len2 + len3)
        let streamChunk = (regenSize + 3) / 4
        let regen4 = regenSize - 3 * streamChunk
        guard regen4 >= 0 else {
            throw KlyxSigningError.archiveFailed("Invalid 4-stream regenerated size.")
        }

        let start1 = base + 6
        let start2 = start1 + len1
        let start3 = start2 + len2
        let start4 = start3 + len3

        var out: [UInt8] = []
        out.reserveCapacity(regenSize)
        out.append(contentsOf: try huffman.decodeStream(from: payload[start1..<start2], regeneratedCount: streamChunk))
        out.append(contentsOf: try huffman.decodeStream(from: payload[start2..<start3], regeneratedCount: streamChunk))
        out.append(contentsOf: try huffman.decodeStream(from: payload[start3..<start4], regeneratedCount: streamChunk))
        out.append(contentsOf: try huffman.decodeStream(
            from: payload[start4..<(start4 + len4)],
            regeneratedCount: regen4
        ))
        return out
    }

    static func guardOutputGrowth(current: Int, adding: Int) throws {
        guard adding >= 0, current + adding <= maxUncompressedBytes else {
            throw KlyxSigningError.archiveFailed("Zstandard uncompressed payload exceeds 512 MiB limit.")
        }
    }

    private static func readLE32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
