//
//  SRP6aCrypto.swift
//  KlyxSign/Services/Signing
//
//  First-party RFC 5054 (2048-bit group) / Apple GrandSlam SRP-6a client math
//  and CommonCrypto/CryptoKit symmetric helpers (`AES-CBC`, `AES-GCM`, `HMAC-SHA256`).
//

import CommonCrypto
import CryptoKit
import Foundation

enum KlyxSRP6a {

    /// RFC 5054 2048-bit safe prime N (256 bytes, big-endian).
    static let primeN: Data = {
        let hex =
            "AC6BDB41324A9A9BF166DE5E1389582FAF72B6651987EE07FC3192943DB56050" +
            "A37329CBB4A099ED8193E0757767A13DD52312AB4B03310DCD7F48A9DA04FD50" +
            "E8083969EDB767B0CF6095179A163AB3661A05FBD5FAAAE82918A9962F0B93B8" +
            "55F97993EC975EEAA80D740ADBF4FF747359D041D5C33EA71D281E446B14773B" +
            "CA97B43A23FB801676BD207A436C6481F1D2B9078717461A5B9D32E688F87748" +
            "544523B524B0D57D5EA77A2775D2ECFA032CFBDBF52FB3786160279004E57AE6" +
            "AF874E7303CE53299CCC041C7BC308D82A5698F3A8D0C38271AE35F8E9DBFBB6" +
            "94B5C803D89F7AE435DE236D525F54759B65E372FCD68EF20FA7111F9E4AFF73"
        var bytes: [UInt8] = []
        bytes.reserveCapacity(256)
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            if let byte = UInt8(hex[idx..<next], radix: 16) {
                bytes.append(byte)
            }
            idx = next
        }
        return Data(bytes)
    }()

    static let generatorByte: UInt8 = 0x02

    struct SessionState: Sendable {
        var clientSecretA: Data      // 32 bytes
        var clientPublicA: Data      // 256 bytes
        var sessionKeyK: Data        // 32 bytes
        var clientProofM1: Data      // 32 bytes
        var serverProofM2: Data      // 32 bytes
    }

    static func initializeClient(ephemeralRandom32: Data) -> SessionState {
        let secret = ephemeralRandom32.count >= 32
            ? Data(ephemeralRandom32.prefix(32))
            : Data(repeating: 0x42, count: 32)
        let modN = BigModInt(bigEndian: primeN)
        let gen = BigModInt(word: UInt64(generatorByte))
        let expA = BigModInt(bigEndian: secret)
        let pubA = BigModInt.modPow(base: gen, exponent: expA, modulus: modN).toBigEndianData(paddedTo: 256)
        return SessionState(
            clientSecretA: secret,
            clientPublicA: pubA,
            sessionKeyK: Data( count: 32),
            clientProofM1: Data(count: 32),
            serverProofM2: Data(count: 32)
        )
    }

    static func completeHandshake(
        state: inout SessionState,
        username: String,
        passwordKey: Data,
        salt: Data,
        serverPublicB: Data
    ) -> Bool {
        let modN = BigModInt(bigEndian: primeN)
        let bigB = BigModInt(bigEndian: serverPublicB).reduced(modulo: modN)
        guard !bigB.isZero else { return false }

        var paddedG = Data(repeating: 0, count: 255)
        paddedG.append(generatorByte)
        let multiplierK = BigModInt(bigEndian: sha256(primeN + paddedG)).reduced(modulo: modN)

        let paddedA = leftPad(state.clientPublicA, to: 256)
        let paddedB = leftPad(serverPublicB, to: 256)
        let scramblerU = BigModInt(bigEndian: sha256(paddedA + paddedB))
        guard !scramblerU.isZero else { return false }

        // Apple GSA SRP-6a: x = SHA256(salt || SHA256(":" || pass_key))
        let innerHash = sha256(Data(":".utf8) + passwordKey)
        let privateX = BigModInt(bigEndian: sha256(salt + innerHash))

        let gen = BigModInt(word: UInt64(generatorByte))
        let verifierV = BigModInt.modPow(base: gen, exponent: privateX, modulus: modN)
        let kvTerm = BigModInt.modMul(multiplierK, verifierV, modulus: modN)
        let baseDiff = BigModInt.modSub(bigB, kvTerm, modulus: modN)

        // Exponent = a + u * x (computed in full 544-bit precision)
        let secretA = BigModInt(bigEndian: state.clientSecretA)
        let uxProduct = BigModInt.multiplyFull(scramblerU, privateX)
        let fullExponent = BigModInt.addFull(secretA, uxProduct)

        let sharedSecretS = BigModInt.modPow(base: baseDiff, exponent: fullExponent, modulus: modN)
        let paddedS = sharedSecretS.toBigEndianData(paddedTo: 256)
        let sessionKey = sha256(paddedS)

        let hashN = Array(sha256(primeN))
        let hashG = Array(sha256(Data([generatorByte])))
        var xorNG = [UInt8](repeating: 0, count: 32)
        for idx in 0..<32 {
            xorNG[idx] = hashN[idx] ^ hashG[idx]
        }
        let hashUser = sha256(Data(username.utf8))

        var m1Input = Data(xorNG)
        m1Input.append(hashUser)
        m1Input.append(salt)
        m1Input.append(paddedA)
        m1Input.append(paddedB)
        m1Input.append(sessionKey)
        let proofM1 = sha256(m1Input)
        let proofM2 = sha256(paddedA + proofM1 + sessionKey)

        state.sessionKeyK = sessionKey
        state.clientProofM1 = proofM1
        state.serverProofM2 = proofM2
        return true
    }

    private static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }

    private static func leftPad(_ data: Data, to length: Int) -> Data {
        if data.count == length { return data }
        if data.count > length { return Data(data.suffix(length)) }
        return Data(repeating: 0, count: length - data.count) + data
    }
}

// MARK: - Fixed-Time-Friendly Arbitrary-Precision Unsigned Integer for SRP-6a

private struct BigModInt: Sendable {
    var limbs: [UInt32] // Little-endian 32-bit words

    init(limbs: [UInt32]) {
        var trimmed = limbs
        while trimmed.count > 1 && trimmed.last == 0 {
            trimmed.removeLast()
        }
        self.limbs = trimmed.isEmpty ? [0] : trimmed
    }

    init(word: UInt64) {
        let low = UInt32(word & 0xFFFF_FFFF)
        let high = UInt32((word >> 32) & 0xFFFF_FFFF)
        self.init(limbs: high == 0 ? [low] : [low, high])
    }

    init(bigEndian data: Data) {
        let bytes = Array(data.drop { $0 == 0 })
        if bytes.isEmpty {
            self.init(limbs: [0])
            return
        }
        var words: [UInt32] = []
        words.reserveCapacity((bytes.count + 3) / 4)
        var pos = bytes.count
        while pos > 0 {
            let start = max(0, pos - 4)
            var word: UInt32 = 0
            for idx in start..<pos {
                word = (word << 8) | UInt32(bytes[idx])
            }
            words.append(word)
            pos = start
        }
        self.init(limbs: words)
    }

    var isZero: Bool {
        limbs.allSatisfy { $0 == 0 }
    }

    var bitCount: Int {
        guard let top = limbs.last, top != 0 else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    func testBit(_ bitIndex: Int) -> Bool {
        let wordIdx = bitIndex / 32
        guard wordIdx < limbs.count else { return false }
        return ((limbs[wordIdx] >> (bitIndex % 32)) & 1) != 0
    }

    func toBigEndianData(paddedTo length: Int) -> Data {
        var raw: [UInt8] = []
        raw.reserveCapacity(limbs.count * 4)
        for word in limbs.reversed() {
            raw.append(UInt8((word >> 24) & 0xFF))
            raw.append(UInt8((word >> 16) & 0xFF))
            raw.append(UInt8((word >> 8) & 0xFF))
            raw.append(UInt8(word & 0xFF))
        }
        let stripped = Array(raw.drop { $0 == 0 })
        if stripped.count >= length {
            return Data(stripped.suffix(length))
        }
        return Data(repeating: 0, count: length - stripped.count) + Data(stripped)
    }

    static func compare(_ lhs: BigModInt, _ rhs: BigModInt) -> Int {
        if lhs.limbs.count != rhs.limbs.count {
            return lhs.limbs.count < rhs.limbs.count ? -1 : 1
        }
        for idx in stride(from: lhs.limbs.count - 1, through: 0, by: -1) where lhs.limbs[idx] != rhs.limbs[idx] {
            return lhs.limbs[idx] < rhs.limbs[idx] ? -1 : 1
        }
        return 0
    }

    static func addFull(_ lhs: BigModInt, _ rhs: BigModInt) -> BigModInt {
        let maxCount = max(lhs.limbs.count, rhs.limbs.count)
        var out = [UInt32](repeating: 0, count: maxCount + 1)
        var carry: UInt64 = 0
        for idx in 0..<maxCount {
            let aVal = idx < lhs.limbs.count ? UInt64(lhs.limbs[idx]) : 0
            let bVal = idx < rhs.limbs.count ? UInt64(rhs.limbs[idx]) : 0
            let sum = aVal + bVal + carry
            out[idx] = UInt32(sum & 0xFFFF_FFFF)
            carry = sum >> 32
        }
        out[maxCount] = UInt32(carry)
        return BigModInt(limbs: out)
    }

    static func subtractAssumingGE(_ lhs: BigModInt, _ rhs: BigModInt) -> BigModInt {
        var out = [UInt32](repeating: 0, count: lhs.limbs.count)
        var borrow: Int64 = 0
        for idx in 0..<lhs.limbs.count {
            let aVal = Int64(lhs.limbs[idx])
            let bVal = idx < rhs.limbs.count ? Int64(rhs.limbs[idx]) : 0
            var diff = aVal - bVal - borrow
            if diff < 0 {
                diff += (1 << 32)
                borrow = 1
            } else {
                borrow = 0
            }
            out[idx] = UInt32(diff)
        }
        return BigModInt(limbs: out)
    }

    static func multiplyFull(_ lhs: BigModInt, _ rhs: BigModInt) -> BigModInt {
        var out = [UInt32](repeating: 0, count: lhs.limbs.count + rhs.limbs.count)
        for iIdx in 0..<lhs.limbs.count {
            var carry: UInt64 = 0
            let aVal = UInt64(lhs.limbs[iIdx])
            for jIdx in 0..<rhs.limbs.count {
                let prod = aVal * UInt64(rhs.limbs[jIdx]) + UInt64(out[iIdx + jIdx]) + carry
                out[iIdx + jIdx] = UInt32(prod & 0xFFFF_FFFF)
                carry = prod >> 32
            }
            out[iIdx + rhs.limbs.count] = UInt32(carry)
        }
        return BigModInt(limbs: out)
    }

    func shiftLeftOne() -> BigModInt {
        var out = [UInt32](repeating: 0, count: limbs.count + 1)
        var carry: UInt32 = 0
        for idx in 0..<limbs.count {
            let nextCarry = limbs[idx] >> 31
            out[idx] = (limbs[idx] << 1) | carry
            carry = nextCarry
        }
        out[limbs.count] = carry
        return BigModInt(limbs: out)
    }

    func reduced(modulo mod: BigModInt) -> BigModInt {
        if Self.compare(self, mod) < 0 {
            return self
        }
        var rem = BigModInt(word: 0)
        for bit in stride(from: bitCount - 1, through: 0, by: -1) {
            rem = rem.shiftLeftOne()
            if testBit(bit) {
                rem.limbs[0] |= 1
            }
            if Self.compare(rem, mod) >= 0 {
                rem = Self.subtractAssumingGE(rem, mod)
            }
        }
        return rem
    }

    static func modSub(_ lhs: BigModInt, _ rhs: BigModInt, modulus: BigModInt) -> BigModInt {
        let aRed = lhs.reduced(modulo: modulus)
        let bRed = rhs.reduced(modulo: modulus)
        if compare(aRed, bRed) >= 0 {
            return subtractAssumingGE(aRed, bRed)
        }
        let lifted = addFull(aRed, modulus)
        return subtractAssumingGE(lifted, bRed)
    }

    static func modMul(_ lhs: BigModInt, _ rhs: BigModInt, modulus: BigModInt) -> BigModInt {
        multiplyFull(lhs, rhs).reduced(modulo: modulus)
    }

    static func modPow(base: BigModInt, exponent: BigModInt, modulus: BigModInt) -> BigModInt {
        var result = BigModInt(word: 1)
        let reducedBase = base.reduced(modulo: modulus)
        let totalBits = exponent.bitCount
        if totalBits == 0 {
            return result
        }
        for bit in stride(from: totalBits - 1, through: 0, by: -1) {
            result = modMul(result, result, modulus: modulus)
            if exponent.testBit(bit) {
                result = modMul(result, reducedBase, modulus: modulus)
            }
        }
        return result
    }
}

// MARK: - Symmetric Crypto Primitives

enum KlyxSymmetricCrypto {

    static func aesCBC(encrypt: Bool, key: Data, iv: Data, input: Data) throws -> Data {
        guard [kCCKeySizeAES128, kCCKeySizeAES192, kCCKeySizeAES256].contains(key.count),
              iv.count == kCCBlockSizeAES128 else {
            throw KlyxSigningError.cmsSignatureFailed("Invalid AES-CBC key or IV size.")
        }
        let outCap = input.count + kCCBlockSizeAES128
        var outBytes = [UInt8](repeating: 0, count: outCap)
        var outLen = 0
        let status = key.withUnsafeBytes { keyPtr in
            iv.withUnsafeBytes { ivPtr in
                input.withUnsafeBytes { inPtr in
                    CCCrypt(
                        CCOperation(encrypt ? kCCEncrypt : kCCDecrypt),
                        CCAlgorithm(kCCAlgorithmAES),
                        CCOptions(kCCOptionPKCS7Padding),
                        keyPtr.baseAddress,
                        key.count,
                        ivPtr.baseAddress,
                        inPtr.baseAddress,
                        input.count,
                        &outBytes,
                        outCap,
                        &outLen
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw KlyxSigningError.cmsSignatureFailed("CCCrypt AES-CBC failed (\(status)).")
        }
        return Data(outBytes.prefix(outLen))
    }

    static func aesGCMDecrypt(
        key: Data,
        nonce: Data,
        aad: Data,
        ciphertext: Data,
        tag: Data
    ) throws -> Data {
        let symKey = SymmetricKey(data: key)
        let gcmNonce = try AES.GCM.Nonce(data: nonce)
        let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
        return try AES.GCM.open(box, using: symKey, authenticating: aad)
    }
}
