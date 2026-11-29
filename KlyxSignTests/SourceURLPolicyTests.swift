import Foundation
import XCTest
@testable import KlyxSign

final class SourceURLPolicyTests: XCTestCase {
    func testBareHostsAndExplicitWebURLsNormalize() throws {
        XCTAssertEqual(SourceURLPolicy.normalize(" repo.example.com/feed.json ")?.absoluteString,
                       "https://repo.example.com/feed.json")
        XCTAssertEqual(SourceURLPolicy.normalize("HTTPS://Repo.example.com/feed.json")?.scheme?.lowercased(), "https")
        XCTAssertEqual(SourceURLPolicy.normalize("http://127.0.0.1:8080/feed.json")?.host, "127.0.0.1")
    }

    func testCredentialsFragmentsAndNonWebSchemesAreRejected() {
        XCTAssertNil(SourceURLPolicy.normalize("https://user:password@example.com/repo.json"))
        XCTAssertNil(SourceURLPolicy.normalize("https://example.com/repo.json#fragment"))
        XCTAssertNil(SourceURLPolicy.normalize("file:///tmp/repo.json"))
        XCTAssertNil(SourceURLPolicy.normalize("ftp://example.com/repo.json"))
        XCTAssertNil(SourceURLPolicy.normalize("klyxsign://source?url=https://example.com"))
    }

    func testMalformedAndOversizedURLInputIsRejected() {
        XCTAssertNil(SourceURLPolicy.normalize(""))
        XCTAssertNil(SourceURLPolicy.normalize("not a url"))
        XCTAssertNil(SourceURLPolicy.normalize(String(repeating: "a", count: SourceURLPolicy.maximumURLBytes + 1)))
        XCTAssertTrue(URL(string: "https:///repo.json").map { !SourceURLPolicy.isAllowed($0) } ?? true)
    }

    func testCredentialImportDeepLinkUsesGenericImportRoute() throws {
        let url = try XCTUnwrap(URL(string: "klyxsign://import-cert"))
        XCTAssertTrue(KlyxDeepLink.isCredentialImportRouteHost(url.host ?? ""))
        XCTAssertTrue(KlyxDeepLink.isCredentialImportRouteHost("IMPORT-CERT"))
        XCTAssertFalse(KlyxDeepLink.isCredentialImportRouteHost("source"))
    }

    func testInstallDeepLinksRequirePublicAbsoluteHTTPS() {
        XCTAssertEqual(KlyxDeepLink.httpsInstallLinkTarget("https://example.com/app.ipa"),
                       "https://example.com/app.ipa")
        XCTAssertNil(KlyxDeepLink.httpsInstallLinkTarget("http://example.com/app.ipa"))
        XCTAssertNil(KlyxDeepLink.httpsInstallLinkTarget("example.com/app.ipa"))
        XCTAssertNil(KlyxDeepLink.httpsInstallLinkTarget("https://user:password@example.com/app.ipa"))
        XCTAssertNil(KlyxDeepLink.httpsInstallLinkTarget("https://example.com/app.ipa#fragment"))
    }
}
