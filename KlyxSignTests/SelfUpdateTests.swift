import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class SelfUpdateTests: XCTestCase {

    func testOfficialFeedReleaseIsParsedAndValidated() throws {
        let checksum = String(repeating: "a", count: 64)
        let feed: [String: Any] = [
            "name": "KlyxSign",
            "identifier": Klyx.bundleID,
            "latest": [
                "version": "1.4.0",
                "tag": "v1.4.0",
                "downloadURL": "https://github.com/raynmahbub/KlyxSign/releases/download/v1.4.0/KlyxSign.ipa",
                "sha256": checksum,
                "minOS": "16.0",
                "published": "2026-11-30T12:00:00Z"
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: feed)
        let release = try XCTUnwrap(KlyxSelfUpdateService.parseRelease(from: data))

        XCTAssertEqual(release.version, "1.4.0")
        XCTAssertEqual(release.sha256Hex, checksum)
        XCTAssertEqual(release.minimumOS, "16.0")
        XCTAssertEqual(release.releaseURL.absoluteString,
                       "https://github.com/raynmahbub/KlyxSign/releases/tag/v1.4.0")
        XCTAssertTrue(release.downloadURL.absoluteString.hasSuffix("KlyxSign.ipa"))
    }

    func testEmptyFeedAndLegacyVersionArrayAreSupported() throws {
        let empty: [String: Any] = ["identifier": Klyx.bundleID, "latest": NSNull(), "versions": []]
        XCTAssertNil(try KlyxSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: empty)))

        let legacy: [String: Any] = [
            "identifier": Klyx.bundleID,
            "versions": [[
                "version": "1.2.0",
                "url": "https://github.com/raynmahbub/KlyxSign/releases/download/v1.2.0/KlyxSign.ipa"
            ]]
        ]
        XCTAssertEqual(
            try KlyxSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: legacy))?.version,
            "1.2.0"
        )
    }

    func testSelfUpdateRejectsWrongProductAndUntrustedDownloadURLs() throws {
        let wrongProduct: [String: Any] = ["identifier": "org.example.other", "latest": NSNull()]
        XCTAssertThrowsError(try KlyxSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: wrongProduct))) { error in
            guard let updateError = error as? KlyxSelfUpdateError, updateError == .wrongProduct else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let untrusted: [String: Any] = [
            "identifier": Klyx.bundleID,
            "latest": [
                "version": "9.9.9",
                "downloadURL": "https://example.org/KlyxSign.ipa"
            ]
        ]
        XCTAssertThrowsError(try KlyxSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: untrusted)))
    }

    func testReleaseVersionOrderingIsConservativeAcrossChannels() {
        XCTAssertEqual(KlyxReleaseVersion.isNewer("1.2.1", than: "1.2.0"), true)
        XCTAssertEqual(KlyxReleaseVersion.isNewer("1.2.0", than: "1.2.0-beta.2"), true)
        XCTAssertEqual(KlyxReleaseVersion.isNewer("1.2.0-beta.2", than: "1.2.0"), false)
        XCTAssertEqual(KlyxReleaseVersion.isNewer("nightly.20261130+abc", than: "nightly.20261129+xyz"), true)
        XCTAssertNil(KlyxReleaseVersion.isNewer("nightly.20261130+abc", than: "1.2.0"))
    }

    func testCloneBundleIdentifierMustBeWellFormedAndDifferent() {
        XCTAssertTrue(BundleIdentifierRules.isValid("org.example.clone"))
        XCTAssertFalse(BundleIdentifierRules.isValid("org"))
        XCTAssertFalse(BundleIdentifierRules.isValid("org..clone"))
        XCTAssertFalse(BundleIdentifierRules.isValid("org.example.with_underscore"))
        XCTAssertFalse(BundleIdentifierRules.isValid("org.example.with space"))
        XCTAssertFalse(BundleIdentifierRules.isValid(String(repeating: "a", count: 256)))
    }
}
