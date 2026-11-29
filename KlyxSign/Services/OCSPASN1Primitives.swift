//
//  OCSPASN1Primitives.swift
//  KlyxSign/Services
//
//  Low-level ASN.1 DER cursor, TLV encoders, GeneralizedTime/UTCTime parsers,
//  and synthetic RFC 6960 DER builders shared by `OCSPDERCodec` and unit tests.
//

import Foundation

struct DERItem {
    let tag: UInt8
    let value: Data
    let rawTLV: Data
}

struct DERCursor {
    private let bytes: [UInt8]
    private var offset: Int = 0

    init(data: Data) {
        self.bytes = [UInt8](data)
    }

    mutating func nextItem() -> DERItem? {
        guard offset + 2 <= bytes.count else { return nil }
        let start = offset
        let tag = bytes[offset]
        let firstLen = bytes[offset + 1]
        var headerLen = 2
        var contentLen = 0

        if firstLen < 0x80 {
            contentLen = Int(firstLen)
        } else if firstLen == 0x80 {
            return nil
        } else {
            let octetsCount = Int(firstLen & 0x7F)
            guard octetsCount >= 1, octetsCount <= 4, offset + 2 + octetsCount <= bytes.count else {
                return nil
            }
            for idx in 0..<octetsCount {
                contentLen = (contentLen << 8) | Int(bytes[offset + 2 + idx])
            }
            headerLen += octetsCount
        }

        guard contentLen >= 0, headerLen + contentLen <= bytes.count - start else {
            return nil
        }
        let valueStart = start + headerLen
        let valueEnd = valueStart + contentLen
        offset = valueEnd
        return DERItem(
            tag: tag,
            value: Data(bytes[valueStart..<valueEnd]),
            rawTLV: Data(bytes[start..<valueEnd])
        )
    }
}

extension OCSPDERCodec {

    nonisolated static func encodeResponderErrorResponse(statusCode: UInt8) -> Data {
        let statusTLV = derTLV(tag: 0x0A, value: Data([statusCode]))
        return derTLV(tag: 0x30, value: statusTLV)
    }

    // swiftlint:disable function_parameter_count
    /// Synthetic BasicOCSPResponse wrapper for tests and fixtures. Optionally
    /// carries RevokedInfo.revocationReason, SingleResponse.nextUpdate, and a
    /// responseExtensions nonce echo — the three RFC 6960 details the parser
    /// must handle.
    nonisolated static func encodeBasicOCSPResponse(certID: OCSPCertID,
                                                    statusTag: UInt8,
                                                    revokedAt: Date? = nil,
                                                    revokedCRLReason: Int? = nil,
                                                    producedAt: Date = Date(),
                                                    nextUpdate: Date? = nil,
                                                    responseNonce: Data? = nil) -> Data {
        let hashAlg = derTLV(tag: 0x30, value: derTLV(tag: 0x06, value: sha1OIDBytes) + Data([0x05, 0x00]))
        let certIDSeq = derTLV(
            tag: 0x30,
            value: hashAlg
                + derTLV(tag: 0x04, value: certID.issuerNameHash)
                + derTLV(tag: 0x04, value: certID.issuerKeyHash)
                + certID.serialTLV
        )
        let certStatusTLV: Data
        if statusTag == 0xA1 {
            let revTime = encodeGeneralizedTime(revokedAt ?? producedAt)
            var revokedInfo = revTime
            if let revokedCRLReason {
                // revocationReason [0] EXPLICIT CRLReason (ENUMERATED)
                let reasonEnum = derTLV(tag: 0x0A, value: Data([UInt8(revokedCRLReason & 0xFF)]))
                revokedInfo += derTLV(tag: 0xA0, value: reasonEnum)
            }
            certStatusTLV = derTLV(tag: 0xA1, value: revokedInfo)
        } else {
            certStatusTLV = derTLV(tag: statusTag, value: Data())
        }
        let thisUpdate = encodeGeneralizedTime(producedAt)
        var singleResponseFields = certIDSeq + certStatusTLV + thisUpdate
        if let nextUpdate {
            // nextUpdate [0] EXPLICIT GeneralizedTime OPTIONAL
            singleResponseFields += derTLV(tag: 0xA0, value: encodeGeneralizedTime(nextUpdate))
        }
        let singleResponse = derTLV(tag: 0x30, value: singleResponseFields)
        let responsesSeq = derTLV(tag: 0x30, value: singleResponse)
        let responderID = derTLV(tag: 0xA2, value: derTLV(tag: 0x04, value: certID.issuerKeyHash))
        let producedAtTLV = encodeGeneralizedTime(producedAt)
        var tbsFields = responderID + producedAtTLV + responsesSeq
        if let responseNonce {
            // responseExtensions [1] EXPLICIT Extensions OPTIONAL
            tbsFields += derTLV(tag: 0xA1, value: nonceExtensionsTLV(nonce: responseNonce))
        }
        let tbsResponseData = derTLV(tag: 0x30, value: tbsFields)
        let sha256RSA = Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B])
        let sigAlg = derTLV(tag: 0x30, value: derTLV(tag: 0x06, value: sha256RSA) + Data([0x05, 0x00]))
        let signatureBits = derTLV(tag: 0x03, value: Data([0x00, 0xAA, 0xBB, 0xCC, 0xDD]))
        let basicResponse = derTLV(tag: 0x30, value: tbsResponseData + sigAlg + signatureBits)
        let responseBytesSeq = derTLV(
            tag: 0x30,
            value: derTLV(tag: 0x06, value: basicOCSPResponseOID) + derTLV(tag: 0x04, value: basicResponse)
        )
        let statusTLV = derTLV(tag: 0x0A, value: Data([0x00]))
        return derTLV(tag: 0x30, value: statusTLV + derTLV(tag: 0xA0, value: responseBytesSeq))
    }
    // swiftlint:enable function_parameter_count

    nonisolated static func canonicalIntegerBytes(_ bytes: Data) -> Data {
        var slice = bytes[...]
        while slice.count > 1 && slice.first == 0x00 {
            slice = slice.dropFirst()
        }
        return Data(slice)
    }

    nonisolated static func parseASN1Time(tag: UInt8, bytes: Data) -> Date? {
        guard tag == 0x17 || tag == 0x18,
              let text = String(data: bytes, encoding: .ascii),
              text.hasSuffix("Z") else {
            return nil
        }
        let body = String(text.dropLast())
        let digitsPart = body.split(separator: ".").first.map(String.init) ?? body
        let yearDigits = tag == 0x17 ? 2 : 4
        guard digitsPart.count >= yearDigits + 10,
              digitsPart.allSatisfy(\.isNumber) else {
            return nil
        }
        var idx = digitsPart.startIndex
        func takeInt(_ count: Int) -> Int? {
            let end = digitsPart.index(idx, offsetBy: count)
            defer { idx = end }
            return Int(digitsPart[idx..<end])
        }
        guard let rawYear = takeInt(yearDigits),
              let month = takeInt(2),
              let day = takeInt(2),
              let hour = takeInt(2),
              let minute = takeInt(2),
              let second = takeInt(2) else {
            return nil
        }
        let year = tag == 0x17 ? (rawYear < 50 ? 2000 + rawYear : 1900 + rawYear) : rawYear
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = second
        return comps.date
    }

    nonisolated static func encodeGeneralizedTime(_ date: Date) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let formatted = String(
            format: "%04d%02d%02d%02d%02d%02dZ",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
        return derTLV(tag: 0x18, value: Data(formatted.utf8))
    }

    nonisolated static func derTLV(tag: UInt8, value: Data) -> Data {
        var encoded = Data([tag])
        let length = value.count
        if length < 0x80 {
            encoded.append(UInt8(length))
        } else {
            var remaining = length
            var lengthBytes: [UInt8] = []
            while remaining > 0 {
                lengthBytes.insert(UInt8(remaining & 0xFF), at: 0)
                remaining >>= 8
            }
            encoded.append(0x80 | UInt8(lengthBytes.count))
            encoded.append(contentsOf: lengthBytes)
        }
        encoded.append(value)
        return encoded
    }
}
