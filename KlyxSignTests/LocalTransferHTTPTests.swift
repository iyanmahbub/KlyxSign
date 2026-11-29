//
//  LocalTransferHTTPTests.swift
//  KlyxSignTests
//
//  The hand-rolled HTTP layer in LocalTransferService.swift is the only first-party
//  code that parses attacker-controllable network bytes, and it is pure functions --
//  so there is no excuse for it to be untested. These cover the request parser
//  (including the malformed-input guards), the multipart extractor (including the
//  binary-safety regression: a file whose bytes contain the boundary string must not
//  be truncated), and the filename/host sanitisation the handler trusts.
//

import XCTest
@testable import KlyxSign

@MainActor
final class LocalTransferHTTPTests: XCTestCase {

    // MARK: - Request parsing

    private func data(_ text: String) -> Data { Data(text.utf8) }

    func testParsesAGetWithHeaders() {
        let raw = data("GET /health HTTP/1.1\r\nHost: klyxsign.local\r\nX-Test: yes\r\n\r\n")
        let request = HTTPRequest.parse(raw)
        XCTAssertEqual(request?.method, "GET")
        XCTAssertEqual(request?.path, "/health")
        XCTAssertEqual(request?.headers["host"], "klyxsign.local")
        XCTAssertEqual(request?.headers["x-test"], "yes")
        XCTAssertEqual(request?.body ?? Data("body-must-be-empty".utf8), Data())
    }

    func testHeaderNamesAreLowercased() {
        let raw = data("GET / HTTP/1.1\r\nCONTENT-LENGTH: 2\r\n\r\nhi")
        let request = HTTPRequest.parse(raw)
        XCTAssertEqual(request?.headers["content-length"], "2")
        XCTAssertEqual(request?.body, data("hi"))
    }

    func testPartialHeadersNeedMoreBytes() {
        XCTAssertNil(HTTPRequest.parse(data("GET / HTTP/1.1\r\nHost: klyxsign")))
    }

    func testIncompleteBodyWaitsForTheRest() {
        let raw = data("POST /upload/x HTTP/1.1\r\nContent-Length: 10\r\n\r\nabc")
        XCTAssertNil(HTTPRequest.parse(raw), "3 of 10 body bytes must not parse as complete")
    }

    func testBodyUsesExactContentLength() {
        let raw = data("POST /upload/x HTTP/1.1\r\nContent-Length: 3\r\n\r\nabc")
        XCTAssertEqual(HTTPRequest.parse(raw)?.body, data("abc"))
    }

    func testTrailingBytesAfterContentLengthAreRejected() {
        let raw = data("POST /upload/x HTTP/1.1\r\nContent-Length: 3\r\n\r\nabcEXTRA")
        XCTAssertNil(HTTPRequest.parse(raw), "pipelined or ambiguously framed bytes are not accepted")
    }

    func testNegativeContentLengthIsMalformedNotAnEmptyBody() {
        let raw = data("POST /upload/x HTTP/1.1\r\nContent-Length: -5\r\n\r\nabc")
        guard case .malformed = HTTPRequest.parseResult(raw) else {
            return XCTFail("A signed or invalid Content-Length must be rejected")
        }
    }

    func testMissingContentLengthCannotFrameAPostBody() {
        let raw = data("POST /upload/x HTTP/1.1\r\n\r\nwhatever-follows")
        guard case .malformed = HTTPRequest.parseResult(raw) else {
            return XCTFail("POST without explicit framing must be rejected")
        }
    }

    func testDuplicateContentLengthAndTransferEncodingAreRejected() {
        let duplicate = data("POST /upload/x HTTP/1.1\r\nContent-Length: 0\r\nContent-Length: 0\r\n\r\n")
        let chunked = data("POST /upload/x HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n")
        guard case .malformed = HTTPRequest.parseResult(duplicate),
              case .malformed = HTTPRequest.parseResult(chunked) else {
            return XCTFail("Unsupported or duplicate body framing must be rejected")
        }
    }

    func testDeclaredBodyLimitIsEnforcedBeforeReceivingBody() {
        let oversized = HTTPRequest.maximumBodyBytes + 1
        let raw = data("POST /upload/x HTTP/1.1\r\nContent-Length: \(oversized)\r\n\r\n")
        guard case .tooLarge = HTTPRequest.parseResult(raw) else {
            return XCTFail("Oversized declared body must be rejected immediately")
        }
    }

    func testMalformedRequestLineAndHeaderAreRejected() {
        let badLine = data("POST  /upload/x HTTP/1.1\r\nContent-Length: 0\r\n\r\n")
        let badHeader = data("POST /upload/x HTTP/1.1\r\nBad Header: value\r\nContent-Length: 0\r\n\r\n")
        guard case .malformed = HTTPRequest.parseResult(badLine),
              case .malformed = HTTPRequest.parseResult(badHeader) else {
            return XCTFail("Malformed request syntax must not be normalized into a valid request")
        }
    }

    // MARK: - Multipart boundary extraction

    func testBoundaryTokenExtractsPlainAndQuotedForms() {
        XCTAssertEqual(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary=abc123"), "abc123")
        XCTAssertEqual(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary=\"abc 123\""), "abc 123")
        XCTAssertEqual(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary=abc; charset=utf-8"), "abc")
        XCTAssertNil(HTTPRequest.boundaryToken(from: "multipart/form-data"))
        XCTAssertNil(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary="))
        XCTAssertNil(HTTPRequest.boundaryToken(from: "application/octet-stream; boundary=abc"))
        XCTAssertNil(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary=bad*token"))
        XCTAssertNil(HTTPRequest.boundaryToken(from: "multipart/form-data; boundary=\(String(repeating: "a", count: 71))"))
    }

    // MARK: - Multipart part extraction

    private func uploadRequest(filename: String,
                               fileContent: Data,
                               boundary: String = "KlyxTestBoundary42") -> HTTPRequest? {
        var body = Data()
        body.append(data("--\(boundary)\r\n"))
        body.append(data("Content-Disposition: form-data; name=\"file\"; filename=\"\(filename)\"\r\n"))
        body.append(data("Content-Type: application/octet-stream\r\n\r\n"))
        body.append(fileContent)
        body.append(data("\r\n--\(boundary)--\r\n"))

        var head = data("POST /upload/token HTTP/1.1\r\nHost: klyxsign.local\r\n")
        head.append(data("Content-Type: multipart/form-data; boundary=\(boundary)\r\n"))
        head.append(data("Content-Length: \(body.count)\r\n\r\n"))
        head.append(body)
        return HTTPRequest.parse(head)
    }

    func testMultipartRoundTripPreservesBytes() {
        let content = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x0D, 0x0A, 0xFF, 0xFE])
        let request = uploadRequest(filename: "app.ipa", fileContent: content)
        XCTAssertEqual(request?.multipartFilename, "app.ipa")
        XCTAssertEqual(request?.multipartFileData, content)
    }

    func testFileContentContainingTheBoundaryStringIsNotTruncated() {
        // The regression: the parser used to search for the bare boundary bytes, so a
        // file that happened to contain that string was cut in half. Only the
        // CRLF + "--" + boundary delimiter may end the content.
        let content = data("binary-prefix--KlyxTestBoundary42binary-suffix")
        let request = uploadRequest(filename: "odd name.p12", fileContent: content)
        XCTAssertEqual(request?.multipartFilename, "odd name.p12")
        XCTAssertEqual(request?.multipartFileData, content)
    }

    func testContentEndingInCRLFSurvives() {
        // The CRLF before the closing boundary belongs to the delimiter; a CRLF that
        // is part of the file must not be eaten.
        let content = data("line one\r\nline two\r\n")
        let request = uploadRequest(filename: "notes.txt", fileContent: content)
        XCTAssertEqual(request?.multipartFileData, content)
    }

    // MARK: - Session token

    func testTransferAcceptsOnlyArchiveNamesAndZIPHeaders() {
        let zip = Data([0x50, 0x4b, 3, 4])
        XCTAssertTrue(LocalTransferService.acceptsIPA(named: "Example.TIPA", data: zip))
        for name in ["identity.p12", "identity.pfx", "profile.mobileprovision", "pairing.plist"] {
            XCTAssertFalse(LocalTransferService.acceptsIPA(named: name, data: zip))
        }
        XCTAssertFalse(LocalTransferService.acceptsIPA(named: "Example.ipa", data: Data([0, 1])))
    }

    func testSessionTokenUsesCryptographicRandomBytesAndExpectedEncoding() throws {
        let first = try LocalTransferService.makeToken()
        let second = try LocalTransferService.makeToken()
        XCTAssertEqual(first.count, 32)
        XCTAssertTrue(first.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertNotEqual(first, second)
    }

    // MARK: - Filename sanitisation

    func testSanitiseKeepsOrdinaryNames() {
        XCTAssertEqual(LocalTransferService.sanitize("My App.ipa"), "My App.ipa")
        XCTAssertEqual(LocalTransferService.sanitize("cert.p12"), "cert.p12")
    }

    func testSanitiseReducesToLastPathComponent() {
        // A traversal attempt cannot escape the inbox: only the basename survives.
        XCTAssertEqual(LocalTransferService.sanitize("../evil.ipa"), "evil.ipa")
        XCTAssertEqual(LocalTransferService.sanitize("a/b/c.ipa"), "c.ipa")
    }

    func testSanitiseRejectsUnusableNames() {
        XCTAssertNil(LocalTransferService.sanitize(""))
        XCTAssertNil(LocalTransferService.sanitize("."))
        XCTAssertNil(LocalTransferService.sanitize(".."))
        XCTAssertNil(LocalTransferService.sanitize("ünïcode.ipa"), "non-ASCII is refused, not guessed at")
        XCTAssertNil(LocalTransferService.sanitize("semi;colon.ipa"))
    }

    // MARK: - Host header rule

    func testIPAddressRecognition() {
        XCTAssertTrue(LocalTransferService.isIPAddress("192.168.1.1"))
        XCTAssertTrue(LocalTransferService.isIPAddress("0.0.0.0"))
        XCTAssertFalse(LocalTransferService.isIPAddress("256.1.1.1"))
        XCTAssertFalse(LocalTransferService.isIPAddress("1.2.3"))
        XCTAssertFalse(LocalTransferService.isIPAddress("1.2.3.4.5"))
        XCTAssertFalse(LocalTransferService.isIPAddress("klyxsign.local"))
    }
}
