//
//  GrandSlamTwoFactorFallbackTests.swift
//  KlyxSignTests
//
//  Exercises trusted-device legacy routing with an in-memory URLProtocol. The
//  tests validate the request-to-submit state transition without contacting Apple.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

private final class GrandSlamURLProtocolStub: URLProtocol {
    typealias Responder = (URLRequest) -> (status: Int, body: Data)

    private static let lock = NSLock()
    private static var responder: Responder?
    private static var recordedRequests: [URLRequest] = []

    static func configure(responder: @escaping Responder) {
        lock.lock()
        self.responder = responder
        recordedRequests = []
        lock.unlock()
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    private static func respond(to request: URLRequest) -> (status: Int, body: Data)? {
        lock.lock()
        defer { lock.unlock() }
        recordedRequests.append(request)
        return responder?(request)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url,
              let result = Self.respond(to: request),
              let response = HTTPURLResponse(
                url: url,
                statusCode: result.status,
                httpVersion: "HTTP/1.1",
                headerFields: nil
              ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class GrandSlamTwoFactorFallbackTests: XCTestCase {

    @MainActor
    func testTrustedDeviceRequestFallsBackWhenJSONRouteIsUnavailable() async throws {
        let successBody = try Self.successPropertyList()
        GrandSlamURLProtocolStub.configure { request in
            let path = request.url?.absoluteString ?? ""
            if path == GrandSlamTwoFactorProtocol.trustedDeviceRequestPath,
               request.httpMethod == "PUT" {
                return (405, Data())
            }
            if path == GrandSlamTwoFactorProtocol.legacyTrustedDeviceRequestPath,
               request.httpMethod == "GET" {
                return (200, Data())
            }
            if path == GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath,
               request.httpMethod == "GET" {
                return (200, successBody)
            }
            return (500, Data())
        }

        let urlSession = Self.makeURLSession()
        defer { urlSession.invalidateAndCancel() }
        try await verifyTrustedDevice(session: Self.completeSession(), urlSession: urlSession)

        let requests = GrandSlamURLProtocolStub.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].httpMethod, "PUT")
        XCTAssertEqual(requests[0].url?.absoluteString, GrandSlamTwoFactorProtocol.trustedDeviceRequestPath)
        XCTAssertEqual(requests[1].httpMethod, "GET")
        XCTAssertEqual(requests[1].url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceRequestPath)
        XCTAssertEqual(requests[2].httpMethod, "GET")
        XCTAssertEqual(requests[2].url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath)
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "security-code"), "004281")
        XCTAssertNil(requests[2].httpBody)
    }

    @MainActor
    func testTrustedDeviceUsesLegacyFlowWhenSessionHeadersAreMissing() async throws {
        let successBody = try Self.successPropertyList()
        GrandSlamURLProtocolStub.configure { request in
            let path = request.url?.absoluteString ?? ""
            if path == GrandSlamTwoFactorProtocol.legacyTrustedDeviceRequestPath,
               request.httpMethod == "GET" {
                return (200, Data())
            }
            if path == GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath,
               request.httpMethod == "GET" {
                return (200, successBody)
            }
            return (500, Data())
        }

        let urlSession = Self.makeURLSession()
        defer { urlSession.invalidateAndCancel() }
        try await verifyTrustedDevice(
            session: GrandSlamTwoFactorProtocol.SessionHeaders(sessionID: nil, scnt: nil),
            urlSession: urlSession
        )

        let requests = GrandSlamURLProtocolStub.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "GET")
        XCTAssertEqual(requests[0].url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceRequestPath)
        XCTAssertEqual(requests[1].url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath)
    }

    @MainActor
    func testTrustedDeviceSubmitFallsBackWhenJSONValidationRouteIsUnavailable() async throws {
        let successBody = try Self.successPropertyList()
        GrandSlamURLProtocolStub.configure { request in
            let path = request.url?.absoluteString ?? ""
            if path == GrandSlamTwoFactorProtocol.trustedDeviceRequestPath,
               request.httpMethod == "PUT" {
                return (200, Data())
            }
            if path == GrandSlamTwoFactorProtocol.trustedDeviceSubmitPath,
               request.httpMethod == "POST" {
                return (410, Data())
            }
            if path == GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath,
               request.httpMethod == "GET" {
                return (200, successBody)
            }
            return (500, Data())
        }

        let urlSession = Self.makeURLSession()
        defer { urlSession.invalidateAndCancel() }
        try await verifyTrustedDevice(session: Self.completeSession(), urlSession: urlSession)

        let requests = GrandSlamURLProtocolStub.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].httpMethod, "PUT")
        XCTAssertEqual(requests[1].httpMethod, "POST")
        XCTAssertEqual(requests[1].url?.absoluteString, GrandSlamTwoFactorProtocol.trustedDeviceSubmitPath)
        XCTAssertEqual(requests[2].httpMethod, "GET")
        XCTAssertEqual(requests[2].url?.absoluteString, GrandSlamTwoFactorProtocol.legacyTrustedDeviceSubmitPath)
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "security-code"), "004281")
    }

    @MainActor
    private func verifyTrustedDevice(
        session: GrandSlamTwoFactorProtocol.SessionHeaders,
        urlSession: URLSession
    ) async throws {
        let anisette = AppleAccount.AnisetteBundle(
            headers: [
                "X-Mme-Client-Info": "aligned-client",
                "User-Agent": "aligned-agent",
                "X-Apple-I-MD": "md-value"
            ],
            clientInfo: "aligned-client",
            userAgent: "aligned-agent"
        )
        try await AppleAccount.verifyTwoFactor(
            kind: .trustedDevice,
            dsid: "12345",
            idmsToken: "idms-token",
            anisette: anisette,
            session: session,
            twoFactorProvider: { challenge in
                XCTAssertEqual(challenge, .trustedDeviceCode)
                return "004281"
            },
            urlSession: urlSession
        )
    }

    private static func makeURLSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GrandSlamURLProtocolStub.self]
        return URLSession(configuration: configuration)
    }

    private static func completeSession() -> GrandSlamTwoFactorProtocol.SessionHeaders {
        GrandSlamTwoFactorProtocol.SessionHeaders(sessionID: "session-id", scnt: "session-count")
    }

    private static func successPropertyList() throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: ["ec": 0], format: .xml, options: 0)
    }
}
