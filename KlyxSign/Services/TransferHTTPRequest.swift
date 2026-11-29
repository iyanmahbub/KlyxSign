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
        guard ["GET", "POST"].contains(method), path.hasPrefix("/"),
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
            guard method != "POST" else { return .malformed }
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
        guard let contentType = headers["content-type"],
              let token = Self.boundaryToken(from: contentType) else { return nil }
        let open = Data(("--" + token).utf8)
        guard let start = body.range(of: open),
              let headersEnd = body.range(of: Data("\r\n\r\n".utf8), in: start.upperBound..<body.endIndex) else { return nil }

        let contentStart = headersEnd.upperBound
        // The part *delimiter* is CRLF + "--" + boundary. Searching for the bare
        // boundary (the earlier behaviour) truncated any file whose bytes happened
        // to contain that string; only the delimited form ends the content.
        let delimiter = Data(("\r\n--" + token).utf8)
        guard let closing = body.range(of: delimiter, in: contentStart..<body.endIndex) else { return nil }
        guard contentStart <= closing.lowerBound else { return nil }
        return Data(body[contentStart..<closing.lowerBound])
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: return "OK"
        case 400: return "Bad Request"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 408: return "Request Timeout"
        case 413: return "Payload Too Large"
        case 415: return "Unsupported Media Type"
        case 421: return "Misdirected Request"
        case 431: return "Request Header Fields Too Large"
        case 500: return "Internal Server Error"
        case 503: return "Service Unavailable"
        default: return "Error"
        }
    }
}
