import Foundation

// MARK: - Minimal HTTP/1.1 request parsing

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    /// Parses a complete request, or returns nil if more bytes are needed.
    static func parse(_ data: Data) -> HTTPRequest? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerEnd = data.range(of: separator) else { return nil }

        let headerData = data[data.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }

        var lines = headerText.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[line.startIndex..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = value
        }

        let bodyStart = headerEnd.upperBound
        let available = data.distance(from: bodyStart, to: data.endIndex)

        // Content-Length delimits the body. A negative or unparseable value is a
        // malformed request: treat the body as empty rather than crashing in
        // `index(_:offsetBy:)`. With no Content-Length at all, the body is
        // whatever follows the headers (this server answers one request per
        // connection and closes, so connection-close is a real delimiter here).
        let body: Data
        if let lengthString = headers["content-length"] {
            guard let length = Int(lengthString), length >= 0 else {
                return HTTPRequest(method: String(requestLine[0]),
                                   path: String(requestLine[1]),
                                   headers: headers,
                                   body: Data())
            }
            guard available >= length else { return nil }  // wait for the rest
            body = Data(data[bodyStart..<data.index(bodyStart, offsetBy: length)])
        } else {
            body = Data(data[bodyStart...])
        }
        return HTTPRequest(method: String(requestLine[0]),
                           path: String(requestLine[1]),
                           headers: headers,
                           body: body)
    }

    /// The boundary token from a multipart Content-Type header: without the leading
    /// `--`, without quotes, and without any trailing parameter.
    static func boundaryToken(from contentType: String) -> String? {
        guard let boundaryRange = contentType.range(of: "boundary=") else { return nil }
        var token = String(contentType[boundaryRange.upperBound...])
        if let semicolon = token.firstIndex(of: ";") {
            token = String(token[token.startIndex..<semicolon])
        }
        token = token.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
        return token.isEmpty ? nil : token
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
