//
//  ZstandardSequences.swift
//  KlyxSign/Services/Signing
//
//  RFC 8878 §3.1.1.3.2 Zstandard sequence bitstream execution and repeat-offset
//  state machine.
//

import Foundation

extension ZstandardDecoder {

    static func readSequenceCount(
        from slice: ArraySlice<UInt8>,
        cursor: inout Int
    ) throws -> Int {
        let b0 = Int(slice[cursor])
        cursor += 1
        if b0 < 128 { return b0 }
        if b0 < 255 {
            guard cursor < slice.endIndex else {
                throw KlyxSigningError.archiveFailed("Truncated Zstandard sequence count.")
            }
            let b1 = Int(slice[cursor])
            cursor += 1
            return ((b0 - 128) << 8) + b1
        }
        guard cursor + 1 < slice.endIndex else {
            throw KlyxSigningError.archiveFailed("Truncated 3-byte Zstandard sequence count.")
        }
        let low = Int(slice[cursor])
        let high = Int(slice[cursor + 1])
        cursor += 2
        return low + (high << 8) + 0x7F00
    }

    // swiftlint:disable:next function_parameter_count
    static func resolveSequenceTable(
        mode: Int,
        slice: ArraySlice<UInt8>,
        cursor: inout Int,
        predefined: ZstdFSETable,
        previous: inout ZstdFSETable?,
        maxSymbol: Int,
        maxLog: Int
    ) throws -> ZstdFSETable {
        switch mode {
        case 0:
            previous = predefined
            return predefined
        case 1:
            guard cursor < slice.endIndex else {
                throw KlyxSigningError.archiveFailed("Missing RLE symbol in Zstandard sequences.")
            }
            let rle = ZstdFSETable.makeRLE(symbol: slice[cursor])
            cursor += 1
            previous = rle
            return rle
        case 2:
            let (decoded, consumed) = try ZstdFSETable.decodeHeader(
                from: slice[cursor..<slice.endIndex],
                maxSymbolLimit: maxSymbol,
                maxAccuracyLog: maxLog
            )
            cursor += consumed
            previous = decoded
            return decoded
        default:
            guard let existing = previous else {
                throw KlyxSigningError.archiveFailed("Zstandard repeat-mode FSE without prior table.")
            }
            return existing
        }
    }

    private static let llBaselines: [Int] = [
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        16, 18, 20, 22, 24, 28, 32, 40, 48, 64, 128, 256, 512, 1024, 2048, 4096,
        8192, 16384, 32768, 65536
    ]
    private static let llExtraBits: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
        13, 14, 15, 16
    ]
    private static let mlBaselines: [Int] = [
        3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18,
        19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34,
        35, 37, 39, 41, 43, 47, 51, 59, 67, 83, 99, 131, 259, 515, 1027, 2051,
        4099, 8195, 16387, 32771, 65539
    ]
    private static let mlExtraBits: [Int] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
        12, 13, 14, 15, 16
    ]

    // swiftlint:disable:next function_parameter_count
    static func executeSequences(
        count: Int,
        bitstream: ArraySlice<UInt8>,
        literals: [UInt8],
        llTable: ZstdFSETable,
        ofTable: ZstdFSETable,
        mlTable: ZstdFSETable,
        repOffsets: inout ZstdRepOffsets,
        output: inout [UInt8]
    ) throws {
        var reader = try ZstdReverseBitReader(slice: bitstream)
        var stateLL = try reader.readBits(llTable.accuracyLog)
        var stateOF = try reader.readBits(ofTable.accuracyLog)
        var stateML = try reader.readBits(mlTable.accuracyLog)
        var litCursor = 0

        for seqIdx in 0..<count {
            let llEntry = llTable.entries[stateLL]
            let ofEntry = ofTable.entries[stateOF]
            let mlEntry = mlTable.entries[stateML]

            let ofCode = Int(ofEntry.symbol)
            let mlCode = Int(mlEntry.symbol)
            let llCode = Int(llEntry.symbol)
            guard llCode < llBaselines.count, mlCode < mlBaselines.count, ofCode <= 30 else {
                throw KlyxSigningError.archiveFailed("Zstandard sequence symbol out of range.")
            }

            let ofExtra = try reader.readBits(ofCode)
            let offsetValue = (1 << ofCode) + ofExtra
            let matchLength = mlBaselines[mlCode] + (try reader.readBits(mlExtraBits[mlCode]))
            let litLength = llBaselines[llCode] + (try reader.readBits(llExtraBits[llCode]))

            if seqIdx + 1 < count {
                stateLL = llEntry.baseline + (try reader.readBits(Int(llEntry.numBits)))
                stateML = mlEntry.baseline + (try reader.readBits(Int(mlEntry.numBits)))
                stateOF = ofEntry.baseline + (try reader.readBits(Int(ofEntry.numBits)))
            }

            let matchOffset = resolveRepeatOffset(
                offsetValue: offsetValue,
                litLength: litLength,
                repOffsets: &repOffsets
            )
            guard litCursor + litLength <= literals.count else {
                throw KlyxSigningError.archiveFailed("Zstandard sequence literal overrun.")
            }
            try guardOutputGrowth(current: output.count, adding: litLength + matchLength)
            if litLength > 0 {
                output.append(contentsOf: literals[litCursor..<(litCursor + litLength)])
                litCursor += litLength
            }
            guard matchOffset >= 1, matchOffset <= output.count else {
                throw KlyxSigningError.archiveFailed("Zstandard match offset exceeds history window.")
            }
            var copyStart = output.count - matchOffset
            for _ in 0..<matchLength {
                output.append(output[copyStart])
                copyStart += 1
            }
        }

        if litCursor < literals.count {
            let trailing = literals.count - litCursor
            try guardOutputGrowth(current: output.count, adding: trailing)
            output.append(contentsOf: literals[litCursor..<literals.count])
        }
    }

    private static func resolveRepeatOffset(
        offsetValue: Int,
        litLength: Int,
        repOffsets: inout ZstdRepOffsets
    ) -> Int {
        if offsetValue > 3 {
            let actual = offsetValue - 3
            repOffsets = ZstdRepOffsets(first: actual, second: repOffsets.first, third: repOffsets.second)
            return actual
        }
        let adjusted = (litLength == 0) ? (offsetValue + 1) : offsetValue
        switch adjusted {
        case 1:
            return repOffsets.first
        case 2:
            let actual = repOffsets.second
            repOffsets = ZstdRepOffsets(first: actual, second: repOffsets.first, third: repOffsets.third)
            return actual
        case 3:
            let actual = repOffsets.third
            repOffsets = ZstdRepOffsets(first: actual, second: repOffsets.first, third: repOffsets.second)
            return actual
        default:
            let actual = repOffsets.first - 1
            repOffsets = ZstdRepOffsets(first: actual, second: repOffsets.first, third: repOffsets.second)
            return actual
        }
    }
}
