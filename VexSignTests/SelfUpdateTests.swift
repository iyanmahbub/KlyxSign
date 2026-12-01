import Foundation
import VexShared
import XCTest
@testable import VexSign

final class SelfUpdateTests: XCTestCase {

    func testOfficialFeedReleaseIsParsedAndValidated() throws {
        let checksum = String(repeating: "a", count: 64)
        let feed: [String: Any] = [
            "name": "VexSign",
            "identifier": Vex.bundleID,
            "latest": [
                "version": "1.4.0",
                "tag": "v1.4.0",
                "downloadURL": "https://github.com/raynmahbub/VexSign/releases/download/v1.4.0/VexSign.ipa",
                "sha256": checksum,
                "minOS": "16.0",
                "published": "2026-11-30T12:00:00Z"
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: feed)
        let release = try XCTUnwrap(VexSelfUpdateService.parseRelease(from: data))

        XCTAssertEqual(release.version, "1.4.0")
        XCTAssertEqual(release.sha256Hex, checksum)
        XCTAssertEqual(release.minimumOS, "16.0")
        XCTAssertEqual(release.releaseURL.absoluteString,
                       "https://github.com/raynmahbub/VexSign/releases/tag/v1.4.0")
        XCTAssertTrue(release.downloadURL.absoluteString.hasSuffix("VexSign.ipa"))
    }

    func testEmptyFeedAndLegacyVersionArrayAreSupported() throws {
        let empty: [String: Any] = ["identifier": Vex.bundleID, "latest": NSNull(), "versions": []]
        XCTAssertNil(try VexSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: empty)))

        let legacy: [String: Any] = [
            "identifier": Vex.bundleID,
            "versions": [[
                "version": "1.2.0",
                "url": "https://github.com/raynmahbub/VexSign/releases/download/v1.2.0/VexSign.ipa"
            ]]
        ]
        XCTAssertEqual(
            try VexSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: legacy))?.version,
            "1.2.0"
        )
    }

    func testSelfUpdateRejectsWrongProductAndUntrustedDownloadURLs() throws {
        let wrongProduct: [String: Any] = ["identifier": "org.example.other", "latest": NSNull()]
        XCTAssertThrowsError(try VexSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: wrongProduct))) { error in
            guard let updateError = error as? VexSelfUpdateError, updateError == .wrongProduct else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        let untrusted: [String: Any] = [
            "identifier": Vex.bundleID,
            "latest": [
                "version": "9.9.9",
                "downloadURL": "https://example.org/VexSign.ipa"
            ]
        ]
        XCTAssertThrowsError(try VexSelfUpdateService.parseRelease(from: JSONSerialization.data(withJSONObject: untrusted)))
    }

    func testReleaseVersionOrderingIsConservativeAcrossChannels() {
        XCTAssertEqual(VexReleaseVersion.isNewer("1.2.1", than: "1.2.0"), true)
        XCTAssertEqual(VexReleaseVersion.isNewer("1.2.0", than: "1.2.0-beta.2"), true)
        XCTAssertEqual(VexReleaseVersion.isNewer("1.2.0-beta.2", than: "1.2.0"), false)
        XCTAssertEqual(VexReleaseVersion.isNewer("nightly.20261130+abc", than: "nightly.20261129+xyz"), true)
        XCTAssertNil(VexReleaseVersion.isNewer("nightly.20261130+abc", than: "1.2.0"))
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
