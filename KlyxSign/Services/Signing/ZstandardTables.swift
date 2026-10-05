//
//  ZstandardTables.swift
//  KlyxSign/Services/Signing
//
//  First-party RFC 8878 Finite State Entropy (FSE) & canonical Huffman table
//  decoders plus reverse bitstream reader for Zstandard (`data.tar.zst`).
//

import Foundation

// MARK: - Reverse Bitstream Reader (RFC 8878 §4.2.2)

struct ZstdReverseBitReader {
    private let bytes: [UInt8]
    private var bitPosition: Int // Remaining unread bits from index 0

    init(slice: ArraySlice<UInt8>) throws {
        let array = Array(slice)
        guard let lastByte = array.last, lastByte != 0 else {
            throw KlyxSigningError.archiveFailed("Corrupt Zstandard reverse bitstream sentinel.")
        }
        let sentinelBit = 7 - lastByte.leadingZeroBitCount
        self.bytes = array
        self.bitPosition = (array.count - 1) * 8 + sentinelBit
    }

    var remainingBits: Int { max(0, bitPosition) }

    mutating func readBits(_ count: Int) throws -> Int {
        if count == 0 { return 0 }
        guard count > 0, count <= 31 else {
            throw KlyxSigningError.archiveFailed("Invalid Zstandard bit read width (\(count)).")
        }
        guard bitPosition >= 0 else {
            throw KlyxSigningError.archiveFailed("Zstandard bitstream underrun.")
        }
        let actualBits = min(count, bitPosition)
        let zeroPadLow = count - actualBits
        bitPosition -= actualBits
        var value = 0
        for offset in stride(from: actualBits - 1, through: 0, by: -1) {
            let pos = bitPosition + offset
            let bit = Int((bytes[pos >> 3] >> (pos & 7)) & 1)
            value = (value << 1) | bit
        }
        if zeroPadLow > 0 {
            value <<= zeroPadLow
        }
        return value
    }
}

// MARK: - Forward Bitstream Reader (FSE Table Headers)

struct ZstdForwardBitReader {
    let bytes: [UInt8]
    var bitOffset: Int = 0

    var bytesConsumed: Int { (bitOffset + 7) >> 3 }

    mutating func peekBits(_ count: Int) -> Int {
        if count <= 0 { return 0 }
        var acc = 0
        for idx in 0..<count {
            let pos = bitOffset + idx
            let byteIdx = pos >> 3
            if byteIdx < bytes.count {
                let bit = Int((bytes[byteIdx] >> (pos & 7)) & 1)
                acc |= (bit << idx)
            }
        }
        return acc
    }

    mutating func consumeBits(_ count: Int) throws {
        bitOffset += count
        if ((bitOffset + 7) >> 3) > bytes.count + 1 {
            throw KlyxSigningError.archiveFailed("Truncated Zstandard FSE header.")
        }
    }

    mutating func readBits(_ count: Int) throws -> Int {
        let val = peekBits(count)
        try consumeBits(count)
        return val
    }
}

// MARK: - Finite State Entropy (FSE) Table

struct ZstdFSEEntry: Sendable {
    var symbol: UInt8
    var numBits: UInt8
    var baseline: Int
}

struct ZstdFSETable: Sendable {
    var accuracyLog: Int
    var entries: [ZstdFSEEntry]

    static func makeRLE(symbol: UInt8) -> ZstdFSETable {
        ZstdFSETable(
            accuracyLog: 0,
            entries: [ZstdFSEEntry(symbol: symbol, numBits: 0, baseline: 0)]
        )
    }

    static func build(
        normalizedCounts: [Int],
        accuracyLog: Int,
        maxSymbol: Int
    ) throws -> ZstdFSETable {
        let tableSize = 1 << accuracyLog
        let tableMask = tableSize - 1
        var tableSymbols = [UInt8](repeating: 0, count: tableSize)
        var symbolNext = [Int](repeating: 0, count: maxSymbol + 1)

        var highThreshold = tableSize - 1
        for sym in 0...maxSymbol where sym < normalizedCounts.count {
            let count = normalizedCounts[sym]
            if count == -1 {
                guard highThreshold >= 0 else {
                    throw KlyxSigningError.archiveFailed("FSE low-probability symbol overflow.")
                }
                tableSymbols[highThreshold] = UInt8(sym)
                highThreshold -= 1
                symbolNext[sym] = 1
            } else if count > 0 {
                symbolNext[sym] = count
            }
        }

        let step = (tableSize >> 1) + (tableSize >> 3) + 3
        var position = 0
        for sym in 0...maxSymbol where sym < normalizedCounts.count {
            let count = normalizedCounts[sym]
            guard count > 0 else { continue }
            for _ in 0..<count {
                tableSymbols[position] = UInt8(sym)
                repeat {
                    position = (position + step) & tableMask
                } while position > highThreshold
            }
        }
        guard position == 0 else {
            throw KlyxSigningError.archiveFailed("Corrupt Zstandard FSE symbol distribution.")
        }

        var entries = [ZstdFSEEntry](
            repeating: ZstdFSEEntry(symbol: 0, numBits: 0, baseline: 0),
            count: tableSize
        )
        for state in 0..<tableSize {
            let sym = Int(tableSymbols[state])
            let nextState = symbolNext[sym]
            symbolNext[sym] = nextState + 1
            let highBit = Int.bitWidth - 1 - nextState.leadingZeroBitCount
            let numBits = accuracyLog - highBit
            let base = (nextState << numBits) - tableSize
            entries[state] = ZstdFSEEntry(
                symbol: UInt8(sym),
                numBits: UInt8(numBits),
                baseline: base
            )
        }
        return ZstdFSETable(accuracyLog: accuracyLog, entries: entries)
    }

    static func decodeHeader(
        from slice: ArraySlice<UInt8>,
        maxSymbolLimit: Int,
        maxAccuracyLog: Int
    ) throws -> (table: ZstdFSETable, bytesRead: Int) {
        var reader = ZstdForwardBitReader(bytes: Array(slice))
        let accuracyLog = try reader.readBits(4) + 5
        guard accuracyLog <= maxAccuracyLog else {
            throw KlyxSigningError.archiveFailed("Zstandard FSE accuracyLog (\(accuracyLog)) exceeds limit.")
        }
        var remaining = (1 << accuracyLog) + 1
        var threshold = 1 << accuracyLog
        var nbBits = accuracyLog + 1
        var counts = [Int](repeating: 0, count: maxSymbolLimit + 1)
        var symbol = 0
        var previousIsZero = false

        while remaining > 1 && symbol <= maxSymbolLimit {
            if previousIsZero {
                var repeatZero = 0
                while true {
                    let twoBits = try reader.readBits(2)
                    repeatZero += twoBits
                    if twoBits < 3 { break }
                }
                symbol += repeatZero
                if symbol > maxSymbolLimit { break }
            }

            let maxVal = (2 * threshold - 1) - remaining
            let lowPreview = reader.peekBits(nbBits - 1)
            let rawCount: Int
            if lowPreview < maxVal {
                rawCount = lowPreview
                try reader.consumeBits(nbBits - 1)
            } else {
                var fullPreview = reader.peekBits(nbBits)
                if fullPreview >= threshold {
                    fullPreview -= maxVal
                }
                rawCount = fullPreview
                try reader.consumeBits(nbBits)
            }

            let probability = rawCount - 1
            counts[symbol] = probability
            symbol += 1
            previousIsZero = (probability == 0)

            if probability >= 0 {
                remaining -= probability
            } else {
                remaining -= 1 // -1 ("less than 1") consumes 1 slot
            }
            while remaining < threshold && threshold > 1 {
                nbBits -= 1
                threshold >>= 1
            }
        }

        guard remaining == 1, reader.bytesConsumed <= slice.count else {
            throw KlyxSigningError.archiveFailed("Invalid Zstandard FSE distribution sum.")
        }
        let highestSym = max(0, symbol - 1)
        let table = try build(
            normalizedCounts: counts,
            accuracyLog: accuracyLog,
            maxSymbol: min(highestSym, maxSymbolLimit)
        )
        return (table, reader.bytesConsumed)
    }

    // MARK: - Predefined Tables (RFC 8878 §3.1.1.3.2.2.1)

    static let predefinedLitLen: ZstdFSETable = {
        let dist = [
            4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
            2, 2, 2, -1, -1, -1, -1, -1, -1, -1, -1, 1, 1, 1, 1, 1,
            -1, -1, -1, -1
        ]
        // Infallible RFC constant table
        return (try? build(normalizedCounts: dist, accuracyLog: 6, maxSymbol: 35))
            ?? makeRLE(symbol: 0)
    }()

    static let predefinedMatchLen: ZstdFSETable = {
        let dist = [
            1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
            -1, -1, -1, -1, -1
        ]
        return (try? build(normalizedCounts: dist, accuracyLog: 6, maxSymbol: 52))
            ?? makeRLE(symbol: 0)
    }()

    static let predefinedOffset: ZstdFSETable = {
        let dist = [
            1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
            1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1
        ]
        return (try? build(normalizedCounts: dist, accuracyLog: 5, maxSymbol: 28))
            ?? makeRLE(symbol: 0)
    }()
}

// MARK: - Canonical Zstandard Huffman Table (RFC 8878 §4.2.1)

struct ZstdHuffmanTable: Sendable {
    var maxBits: Int
    var symbols: [UInt8]
    var numBits: [UInt8]

    static func decodeTreeDescription(
        from slice: ArraySlice<UInt8>
    ) throws -> (table: ZstdHuffmanTable, bytesRead: Int) {
        guard let headerByte = slice.first else {
            throw KlyxSigningError.archiveFailed("Empty Zstandard Huffman header.")
        }
        let body = slice.dropFirst()
        var weights: [Int] = []
        let consumed: Int

        if headerByte < 128 {
            let compressedSize = Int(headerByte)
            guard body.count >= compressedSize, compressedSize >= 2 else {
                throw KlyxSigningError.archiveFailed("Truncated FSE-compressed Huffman weights.")
            }
            let weightBlock = body.prefix(compressedSize)
            let (fseTable, fseBytes) = try ZstdFSETable.decodeHeader(
                from: weightBlock,
                maxSymbolLimit: 12,
                maxAccuracyLog: 6
            )
            let bitSlice = weightBlock.dropFirst(fseBytes)
            weights = try decodeFSEWeights(from: bitSlice, table: fseTable)
            consumed = 1 + compressedSize
        } else {
            let numWeights = Int(headerByte) - 127
            let neededBytes = (numWeights + 1) / 2
            guard body.count >= neededBytes else {
                throw KlyxSigningError.archiveFailed("Truncated direct Huffman weights.")
            }
            weights.reserveCapacity(numWeights + 1)
            let raw = Array(body.prefix(neededBytes))
            for idx in 0..<numWeights {
                let byte = raw[idx >> 1]
                let nibble = (idx & 1) == 0 ? (byte >> 4) : (byte & 0x0F)
                weights.append(Int(nibble))
            }
            consumed = 1 + neededBytes
        }

        let table = try buildFromWeights(weights)
        return (table, consumed)
    }

    private static func decodeFSEWeights(
        from bitSlice: ArraySlice<UInt8>,
        table: ZstdFSETable
    ) throws -> [Int] {
        var reader = try ZstdReverseBitReader(slice: bitSlice)
        var state1 = try reader.readBits(table.accuracyLog)
        var state2 = try reader.readBits(table.accuracyLog)
        var weights: [Int] = []
        weights.reserveCapacity(256)

        while weights.count < 255 {
            let entry1 = table.entries[state1]
            weights.append(Int(entry1.symbol))
            if reader.remainingBits < Int(entry1.numBits) {
                let entry2 = table.entries[state2]
                weights.append(Int(entry2.symbol))
                break
            }
            state1 = entry1.baseline + (try reader.readBits(Int(entry1.numBits)))

            let entry2 = table.entries[state2]
            weights.append(Int(entry2.symbol))
            if reader.remainingBits < Int(entry2.numBits) {
                let tail = table.entries[state1]
                weights.append(Int(tail.symbol))
                break
            }
            state2 = entry2.baseline + (try reader.readBits(Int(entry2.numBits)))
        }
        return weights
    }

    private static func buildFromWeights(_ partialWeights: [Int]) throws -> ZstdHuffmanTable {
        var weights = partialWeights
        var weightSum = 0
        for weight in weights where weight > 0 {
            guard weight <= 11 else {
                throw KlyxSigningError.archiveFailed("Invalid Huffman weight (\(weight)).")
            }
            weightSum += (1 << (weight - 1))
        }
        guard weightSum > 0 else {
            throw KlyxSigningError.archiveFailed("Empty Zstandard Huffman tree.")
        }

        let maxBits = Int.bitWidth - weightSum.leadingZeroBitCount
        let totalSpace = 1 << maxBits
        let remainder = totalSpace - weightSum
        guard remainder > 0, (remainder & (remainder - 1)) == 0, maxBits <= 11 else {
            throw KlyxSigningError.archiveFailed("Zstandard Huffman weights do not form a complete tree.")
        }
        let lastWeight = remainder.trailingZeroBitCount + 1
        weights.append(lastWeight)
        guard weights.count <= 256 else {
            throw KlyxSigningError.archiveFailed("Zstandard Huffman symbol count exceeds 256.")
        }

        var rankCount = [Int](repeating: 0, count: maxBits + 1)
        for weight in weights where weight > 0 {
            rankCount[weight] += 1
        }

        let tableSize = 1 << maxBits
        var symbols = [UInt8](repeating: 0, count: tableSize)
        var bitsTable = [UInt8](repeating: 0, count: tableSize)

        var rankStart = [Int](repeating: 0, count: maxBits + 1)
        var currentCode = 0
        for weight in 1...maxBits {
            rankStart[weight] = currentCode
            currentCode += rankCount[weight] * (1 << (weight - 1))
        }

        for (symIdx, weight) in weights.enumerated() where weight > 0 {
            let codeBits = maxBits + 1 - weight
            let span = 1 << (weight - 1)
            let start = rankStart[weight]
            rankStart[weight] += span
            for slot in start..<(start + span) {
                symbols[slot] = UInt8(symIdx)
                bitsTable[slot] = UInt8(codeBits)
            }
        }
        return ZstdHuffmanTable(maxBits: maxBits, symbols: symbols, numBits: bitsTable)
    }

    func decodeStream(from slice: ArraySlice<UInt8>, regeneratedCount: Int) throws -> [UInt8] {
        if regeneratedCount == 0 { return [] }
        var reader = try ZstdReverseBitReader(slice: slice)
        var out: [UInt8] = []
        out.reserveCapacity(regeneratedCount)
        var state = try reader.readBits(maxBits)
        let mask = (1 << maxBits) - 1

        for idx in 0..<regeneratedCount {
            let sym = symbols[state]
            let consumed = Int(numBits[state])
            out.append(sym)
            if idx + 1 < regeneratedCount {
                let refill = try reader.readBits(consumed)
                state = ((state << consumed) & mask) | refill
            }
        }
        return out
    }
}
