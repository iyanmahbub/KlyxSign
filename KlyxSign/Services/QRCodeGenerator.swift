//
//  QRCodeGenerator.swift
//  KlyxSign/Services
//
//  Minimal QR encoder (byte mode, EC level M, versions 1-4, mask 0) that
//  produces a module matrix for Features to render with plain SwiftUI
//  rectangles. No CoreImage or UIKit is needed, which keeps the hexagonal
//  boundary intact: Features/ may only import Foundation and SwiftUI.
//
//  The payload is the LAN base URL (short, so it fits versions 1-4 at EC
//  level M). The session PIN is shown as text beside the code, so the code
//  itself never carries a credential. Mask 0 is fixed: every mask is a valid
//  QR, and a fixed mask keeps the encoder small and auditable.

import Foundation
import KlyxShared

enum QRCodeGenerator {
    /// Returns the module matrix for `text`, or nil when the UTF-8 payload does
    /// not fit versions 1-4 at EC level M (62 bytes max).
    static func matrix(for text: String) -> QRCodeMatrix? {
        let bytes = [UInt8](text.utf8)
        guard let version = version(forByteCount: bytes.count) else { return nil }
        let size = 17 + 4 * version
        var modules = [[Bool]](repeating: [Bool](repeating: false, count: size), count: size)
        var reserved = [[Bool]](repeating: [Bool](repeating: false, count: size), count: size)

        drawFunctionPatterns(into: &modules, reserved: &reserved, version: version, size: size)
        let codewords = dataCodewords(for: bytes, version: version)
        placeData(codewords, into: &modules, reserved: &reserved, version: version, size: size)
        applyMask(into: &modules, reserved: &reserved, size: size)
        drawFormatInfo(into: &modules, version: version, size: size)
        return QRCodeMatrix(modules: modules, version: version)
    }

    // MARK: - Version tables (EC level M)

    private static func version(forByteCount count: Int) -> Int? {
        // Data codewords minus the 2-byte byte-mode header.
        for version in 1...4 where count <= dataCapacity(version) - 2 {
            return version
        }
        return nil
    }

    private static func dataCapacity(_ version: Int) -> Int {
        switch version {
        case 1: return 16
        case 2: return 28
        case 3: return 44
        case 4: return 64
        default: return 0
        }
    }

    private static func ecPerBlock(_ version: Int) -> Int {
        switch version {
        case 1: return 10
        case 2: return 16
        case 3: return 26
        case 4: return 18
        default: return 0
        }
    }

    private static func blockCount(_ version: Int) -> Int {
        version == 4 ? 2 : 1
    }

    private static func alignmentCenters(_ version: Int) -> [Int] {
        switch version {
        case 1: return []
        case 2: return [6, 18]
        case 3: return [6, 22]
        case 4: return [6, 26]
        default: return []
        }
    }

    private static func remainderBits(_ version: Int) -> Int {
        version == 1 ? 0 : 7
    }

    // MARK: - Data codewords

    private static func dataCodewords(for bytes: [UInt8], version: Int) -> [UInt8] {
        let capacity = dataCapacity(version)
        var bits: [Bool] = []
        bits.append(contentsOf: [false, true, false, false]) // byte mode 0100
        for shift in (0..<8).reversed() {
            bits.append(((bytes.count >> shift) & 1) == 1)
        }
        for byte in bytes {
            for shift in (0..<8).reversed() {
                bits.append(((byte >> shift) & 1) == 1)
            }
        }
        let terminator = min(4, capacity * 8 - bits.count)
        bits.append(contentsOf: [Bool](repeating: false, count: terminator))
        while bits.count % 8 != 0 {
            bits.append(false)
        }
        var codewords: [UInt8] = []
        for offset in stride(from: 0, to: bits.count, by: 8) {
            var byte: UInt8 = 0
            for bitIdx in 0..<8 {
                byte = (byte << 1) | (bits[offset + bitIdx] ? 1 : 0)
            }
            codewords.append(byte)
        }
        var pad: UInt8 = 0xEC
        while codewords.count < capacity {
            codewords.append(pad)
            pad ^= 0xEC ^ 0x11
        }
        return interleave(codewords, version: version)
    }

    private static func interleave(_ data: [UInt8], version: Int) -> [UInt8] {
        let blocks = blockCount(version)
        let ec = ecPerBlock(version)
        guard blocks > 1 else {
            return data + reedSolomonRemainder(data, ecCount: ec)
        }
        let blockSize = data.count / blocks
        var blocksData: [[UInt8]] = []
        var blocksEC: [[UInt8]] = []
        for blockIdx in 0..<blocks {
            let slice = Array(data[blockIdx * blockSize..<(blockIdx + 1) * blockSize])
            blocksData.append(slice)
            blocksEC.append(reedSolomonRemainder(slice, ecCount: ec))
        }
        var out: [UInt8] = []
        for offset in 0..<blockSize {
            for blockIdx in 0..<blocks {
                out.append(blocksData[blockIdx][offset])
            }
        }
        for offset in 0..<ec {
            for blockIdx in 0..<blocks {
                out.append(blocksEC[blockIdx][offset])
            }
        }
        return out
    }

    // MARK: - Reed-Solomon over GF(256), primitive 0x11D

    private static func gfMultiply(_ x: UInt8, _ y: UInt8) -> UInt8 {
        var lhs = Int(x)
        var rhs = Int(y)
        var result = 0
        while rhs > 0 {
            if rhs & 1 != 0 { result ^= lhs }
            lhs <<= 1
            if lhs & 0x100 != 0 { lhs ^= 0x11D }
            rhs >>= 1
        }
        return UInt8(result)
    }

    private static func reedSolomonDivisor(degree: Int) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: degree - 1) + [1]
        var root: UInt8 = 1
        for _ in 0..<degree {
            for idx in 0..<result.count {
                result[idx] = gfMultiply(result[idx], root)
                if idx + 1 < result.count {
                    result[idx] ^= result[idx + 1]
                }
            }
            root = gfMultiply(root, 2)
        }
        return result
    }

    private static func reedSolomonRemainder(_ data: [UInt8], ecCount: Int) -> [UInt8] {
        let divisor = reedSolomonDivisor(degree: ecCount)
        var result = [UInt8](repeating: 0, count: divisor.count)
        for byte in data {
            let factor = byte ^ result.removeFirst()
            result.append(0)
            for (idx, coef) in divisor.enumerated() {
                result[idx] ^= gfMultiply(coef, factor)
            }
        }
        return result
    }

    // MARK: - Function patterns

    private static func drawFunctionPatterns(into modules: inout [[Bool]],
                                             reserved: inout [[Bool]],
                                             version: Int, size: Int) {
        func set(_ row: Int, _ col: Int, _ dark: Bool) {
            modules[row][col] = dark
            reserved[row][col] = true
        }
        // Timing patterns.
        for pos in 0..<size {
            set(6, pos, pos % 2 == 0)
            set(pos, 6, pos % 2 == 0)
        }
        // Finder patterns with separators.
        drawFinder(atRow: 0, atCol: 0, into: &modules, reserved: &reserved)
        drawFinder(atRow: 0, atCol: size - 7, into: &modules, reserved: &reserved)
        drawFinder(atRow: size - 7, atCol: 0, into: &modules, reserved: &reserved)
        // Alignment patterns.
        let centers = alignmentCenters(version)
        for row in centers {
            for col in centers {
                // Skip the three corners that overlap finder patterns.
                if (row == centers.first && col == centers.first)
                    || (row == centers.first && col == centers.last)
                    || (row == centers.last && col == centers.first) {
                    continue
                }
                for dr in -2...2 {
                    for dc in -2...2 {
                        set(row + dr, col + dc, max(abs(dr), abs(dc)) != 1)
                    }
                }
            }
        }
        // Dark module.
        set(size - 8, 8, true)
        // Format information areas (filled in after masking). The second copy
        // is 7 cells down column 8 (rows size-1...size-7) plus 8 cells along
        // row 8 (cols size-8...size-1); the dark module at (size-8, 8) is not
        // part of it and must stay dark.
        for pos in 0..<6 { set(8, pos, false) }
        set(8, 7, false)
        set(8, 8, false)
        set(7, 8, false)
        for pos in 9..<15 { set(14 - pos, 8, false) }
        for pos in 0..<7 { set(size - 1 - pos, 8, false) }
        for pos in 0..<8 { set(8, size - 8 + pos, false) }
    }

    private static func drawFinder(atRow top: Int, atCol left: Int,
                                   into modules: inout [[Bool]], reserved: inout [[Bool]]) {
        for dr in -1...7 {
            for dc in -1...7 {
                let row = top + dr
                let col = left + dc
                guard row >= 0, row < modules.count, col >= 0, col < modules.count else { continue }
                let dark: Bool
                if dr >= 0, dr <= 6, dc >= 0, dc <= 6 {
                    dark = dr == 0 || dr == 6 || dc == 0 || dc == 6 || (dr >= 2 && dr <= 4 && dc >= 2 && dc <= 4)
                } else {
                    dark = false // separator
                }
                modules[row][col] = dark
                reserved[row][col] = true
            }
        }
    }

    // MARK: - Data placement & masking

    private static func placeData(_ codewords: [UInt8], into modules: inout [[Bool]],
                                  reserved: inout [[Bool]], version: Int, size: Int) {
        var bits: [Bool] = []
        for byte in codewords {
            for shift in (0..<8).reversed() {
                bits.append(((byte >> shift) & 1) == 1)
            }
        }
        bits.append(contentsOf: [Bool](repeating: false, count: remainderBits(version)))
        var index = 0
        var upward = true
        var col = size - 1
        while col > 0 {
            if col == 6 { col -= 1 }
            let rows = upward ? Array((0..<size).reversed()) : Array(0..<size)
            for row in rows {
                for dc in 0..<2 {
                    let targetCol = col - dc
                    if !reserved[row][targetCol] {
                        modules[row][targetCol] = index < bits.count ? bits[index] : false
                        index += 1
                    }
                }
            }
            upward.toggle()
            col -= 2
        }
    }

    private static func applyMask(into modules: inout [[Bool]], reserved: inout [[Bool]], size: Int) {
        // Mask 0: flip data modules where (row + col) is even.
        for row in 0..<size {
            for col in 0..<size where !reserved[row][col] {
                if (row + col) % 2 == 0 {
                    modules[row][col].toggle()
                }
            }
        }
    }

    private struct FormatCell {
        var row: Int
        var col: Int
        var bitIndex: Int
    }

    private static func drawFormatInfo(into modules: inout [[Bool]], version: Int, size: Int) {
        // EC level M = 00, mask 0 = 000 → format data 00000, BCH(15,5).
        let data = 0b00000
        var remainder = data
        for _ in 0..<10 {
            remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537)
        }
        let format = ((data << 10) | (remainder & 0x3FF)) ^ 0x5412
        func bit(_ shift: Int) -> Bool { ((format >> shift) & 1) == 1 }
        // First copy.
        let first: [FormatCell] = [
            FormatCell(row: 8, col: 0, bitIndex: 14), FormatCell(row: 8, col: 1, bitIndex: 13),
            FormatCell(row: 8, col: 2, bitIndex: 12), FormatCell(row: 8, col: 3, bitIndex: 11),
            FormatCell(row: 8, col: 4, bitIndex: 10), FormatCell(row: 8, col: 5, bitIndex: 9),
            FormatCell(row: 8, col: 7, bitIndex: 8), FormatCell(row: 8, col: 8, bitIndex: 7),
            FormatCell(row: 7, col: 8, bitIndex: 6), FormatCell(row: 5, col: 8, bitIndex: 5),
            FormatCell(row: 4, col: 8, bitIndex: 4), FormatCell(row: 3, col: 8, bitIndex: 3),
            FormatCell(row: 2, col: 8, bitIndex: 2), FormatCell(row: 1, col: 8, bitIndex: 1),
            FormatCell(row: 0, col: 8, bitIndex: 0)
        ]
        for cell in first {
            modules[cell.row][cell.col] = bit(cell.bitIndex)
        }
        // Second copy.
        for offset in 0..<7 {
            modules[size - 1 - offset][8] = bit(14 - offset)
        }
        for offset in 0..<8 {
            modules[8][size - 8 + offset] = bit(7 - offset)
        }
    }
}
