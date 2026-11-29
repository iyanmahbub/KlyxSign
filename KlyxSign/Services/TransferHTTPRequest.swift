import Foundation

// MARK: - Minimal HTTP/1.1 request parsing

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    enum ParseResult {
        case needMoreData
        case malformed
        case tooLarge
        case request(HTTPRequest)
    }

    static let maximumBodyBytes = 256 * 1024 * 1024

    /// Parses one strictly framed HTTP/1.1 request. The server does not support
    /// transfer coding, duplicate headers, pipelining or implicit POST bodies.
    static func parseResult(_ data: Data) -> ParseResult {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return .needMoreData }

        let headerData = data[data.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .ascii) else { return .malformed }
        var lines = headerText.components(separatedBy: "\r\n")
        guard let requestLineText = lines.first else { return .malformed }
        lines.removeFirst()
        let requestLine = requestLineText.split(separator: " ", omittingEmptySubsequences: false)
        guard requestLine.count == 3 else { return .malformed }
        let method = String(requestLine[0])
        let path = String(requestLine[1])
        guard ["GET", "POST", "PUT", "DELETE", "OPTIONS", "PROPFIND", "HEAD"].contains(method),
              path.hasPrefix("/"),
              path.utf8.count <= 2_048, path.utf8.allSatisfy({ (0x21...0x7e).contains($0) }),
              requestLine[2] == "HTTP/1.1" else { return .malformed }

        var headers: [String: String] = [:]
        for line in lines {
            guard !line.isEmpty, line.first != " " && line.first != "\t",
                  let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return .malformed }
            let rawName = String(line[..<colon])
            guard Self.isHTTPToken(rawName) else { return .malformed }
            let key = rawName.lowercased()
            guard headers[key] == nil else { return .malformed }
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            guard value.unicodeScalars.allSatisfy({ scalar in
                scalar.value == 9 || (0x20...0x7e).contains(scalar.value)
            }) else { return .malformed }
            headers[key] = value
        }
        guard headers["transfer-encoding"] == nil else { return .malformed }

        let bodyStart = headerEnd.upperBound
        let available = data.distance(from: bodyStart, to: data.endIndex)
        let bodyLength: Int
        if let lengthString = headers["content-length"] {
            guard !lengthString.isEmpty,
                  lengthString.utf8.allSatisfy({ (48...57).contains($0) }),
                  let length = Int(lengthString) else { return .malformed }
            guard length <= maximumBodyBytes else { return .tooLarge }
            bodyLength = length
        } else {
            // POST and PUT carry a body that must be framed explicitly; the
            // remaining methods are bodyless in this server's contract.
            guard method != "POST", method != "PUT" else { return .malformed }
            bodyLength = 0
        }

        guard available >= bodyLength else { return .needMoreData }
        guard available == bodyLength else { return .malformed }
        let body = Data(data[bodyStart..<data.endIndex])
        return .request(HTTPRequest(method: method, path: path, headers: headers, body: body))
    }

    /// Convenience for parser-focused tests and callers that only need complete requests.
    static func parse(_ data: Data) -> HTTPRequest? {
        guard case let .request(request) = parseResult(data) else { return nil }
        return request
    }

    private static func isHTTPToken(_ value: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!#$%&'*+-.^_`|~")
        return !value.isEmpty && value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    /// The validated multipart boundary token, without quotes or delimiter dashes.
    static func boundaryToken(from contentType: String) -> String? {
        let parameters = contentType.split(separator: ";", omittingEmptySubsequences: false)
        guard let rawMediaType = parameters.first,
              String(rawMediaType).trimmingCharacters(in: .whitespaces).lowercased() == "multipart/form-data" else { return nil }
        var boundary: String?
        for parameter in parameters.dropFirst() {
            let pair = parameter.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard pair.count == 2 else { continue }
            guard String(pair[0]).trimmingCharacters(in: .whitespaces).lowercased() != "boundary" else {
                guard boundary == nil else { return nil }
                var value = String(pair[1]).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("\"") || value.hasSuffix("\"") {
                    guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return nil }
                    value = String(value.dropFirst().dropLast())
                }
                boundary = value
                continue
            }
        }
        guard let token = boundary, !token.isEmpty, token.utf8.count <= 70,
              token.last != " " else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'()+_,-./:=? ")
        guard token.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return nil }
        return token
    }

    /// Extracts the first file part of a multipart/form-data body.
    var multipartFilename: String? {
        guard let contentType = headers["content-type"],
              let token = Self.boundaryToken(from: contentType) else { return nil }
        let open = Data(("--" + token).utf8)
        guard let start = body.range(of: open) else { return nil }

        // Within the first part's headers, find filename="...".
        let rest = body[start.upperBound...]
        guard let headersEnd = rest.range(of: Data("\r\n\r\n".utf8)),
              let partHeaders = String(data: rest[rest.startIndex..<headersEnd.lowerBound], encoding: .utf8) else { return nil }

        for line in partHeaders.components(separatedBy: "\r\n") {
            guard let fnRange = line.range(of: "filename=\"") else { continue }
            let after = line[fnRange.upperBound...]
            guard let close = after.firstIndex(of: "\"") else { continue }
            return String(after[after.startIndex..<close])
        }
        return nil
    }

    /// Body bytes of the first multipart part.
    var multipartFileData: Data? {
        multipartParts.first?.data
    }

    /// Every file part of a multipart/form-data body, in order. Parts without a
    /// filename (plain form fields) are skipped. The split delimiter is
    /// CRLF + "--" + boundary, so file bytes that happen to contain the bare
    /// boundary string do not truncate a part.
    var multipartParts: [(filename: String, data: Data)] {
        guard let contentType = headers["content-type"],
              let token = Self.boundaryToken(from: contentType) else { return [] }
        let open = Data(("--" + token).utf8)
        guard let start = body.range(of: open) else { return [] }

        // Everything after the opening delimiter, split on the part delimiter.
        // The closing delimiter is CRLF + "--" + boundary + "--"; its leading
        // CRLF is consumed as the separator, so a file that itself ends in CRLF
        // keeps that CRLF.
        let rest = body[start.upperBound...]
        let separator = Data(("\r\n--" + token).utf8)
        var segments: [Data] = []
        var cursor = rest.startIndex
        while let hit = rest.range(of: separator, in: cursor..<rest.endIndex) {
            segments.append(Data(rest[cursor..<hit.lowerBound]))
            cursor = hit.upperBound
        }
        segments.append(Data(rest[cursor..<rest.endIndex]))
        // The first segment still carries the CRLF that follows the opening
        // delimiter; drop it.
        if let first = segments.first, first.starts(with: Data("\r\n".utf8)) {
            segments[0] = first.dropFirst(2)
        }
        // The last segment is the epilogue after the closing "--".
        if let last = segments.last, last.starts(with: Data("--".utf8)) {
            segments.removeLast()
        }

        var parts: [(filename: String, data: Data)] = []
        for segment in segments {
            guard let headersEnd = segment.range(of: Data("\r\n\r\n".utf8)),
                  let partHeaders = String(data: segment[segment.startIndex..<headersEnd.lowerBound],
                                           encoding: .utf8) else { continue }
            var filename: String?
            for line in partHeaders.components(separatedBy: "\r\n") {
                guard let fnRange = line.range(of: "filename=\"") else { continue }
                let after = line[fnRange.upperBound...]
                guard let close = after.firstIndex(of: "\"") else { continue }
                filename = String(after[after.startIndex..<close])
                break
            }
            guard let name = filename else { continue }
            parts.append((filename: name, data: Data(segment[headersEnd.upperBound...])))
        }
        return parts
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 201: return "Created"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 207: return "Multi-Status"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 405: return "Method Not Allowed"
        case 408: return "Request Timeout"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 416: return "Range Not Satisfiable"
        case 421: return "Misdirected Request"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }
}

// MARK: - RFC 7233 byte ranges

/// A single satisfiable byte range, inclusive on both ends.
struct HTTPByteRange: Equatable {
    var start: Int64
    var end: Int64

    var length: Int64 { end - start + 1 }

    enum ParseResult: Equatable {
        /// No usable Range header: serve the whole representation (200).
        case full
        /// One satisfiable range: serve 206 with Content-Range.
        case satisfiable(HTTPByteRange)
        /// The range starts at or beyond the end of the representation: 416.
        case unsatisfiable
        /// Malformed or unsupported (multi-range, bad units): ignore it and
        /// serve the whole representation, per RFC 7233 §3.1.
        case invalid
    }

    /// Parses a `Range: bytes=start-end` header against `totalLength`.
    ///
    /// Supported forms: `bytes=0-1023` (closed), `bytes=1024-` (open-ended),
    /// and `bytes=-500` (suffix). An end beyond the representation is clamped
    /// to `totalLength - 1`. A start at or beyond `totalLength` is
    /// unsatisfiable. Anything else (including multi-range requests, which
    /// would need a multipart/byteranges body) is invalid and ignored.
    static func parse(_ header: String?, totalLength: Int64) -> ParseResult {
        guard let header, totalLength > 0 else { return .full }
        let trimmed = header.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("bytes=") else { return .invalid }
        let spec = String(trimmed.dropFirst(6))
        // Multi-range requests are deliberately unsupported: one range only.
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return .invalid }
        let startText = String(spec[spec.startIndex..<dash])
        let endText = String(spec[spec.index(after: dash)...])

        if startText.isEmpty {
            // Suffix form: the last N bytes.
            guard let suffix = Int64(endText), suffix > 0 else { return .invalid }
            let start = max(0, totalLength - suffix)
            return .satisfiable(HTTPByteRange(start: start, end: totalLength - 1))
        }
        guard let start = Int64(startText), start >= 0 else { return .invalid }
        guard start < totalLength else { return .unsatisfiable }
        if endText.isEmpty {
            return .satisfiable(HTTPByteRange(start: start, end: totalLength - 1))
        }
        guard let end = Int64(endText), end >= start else { return .invalid }
        return .satisfiable(HTTPByteRange(start: start, end: min(end, totalLength - 1)))
    }
}
