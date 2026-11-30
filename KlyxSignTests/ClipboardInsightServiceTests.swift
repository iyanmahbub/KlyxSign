import XCTest
@testable import KlyxSign

final class ClipboardInsightServiceTests: XCTestCase {
    func testDirectIPACandidatesRequireHTTPSButFeedsMayUseHTTP() {
        XCTAssertNil(ClipboardInsightService.classify("http://example.com/app.ipa"))
        XCTAssertNil(ClipboardInsightService.classify("http://example.com/app.tipa"))
        XCTAssertEqual(
            ClipboardInsightService.classify("https://example.com/app.ipa")?.kind,
            .ipaArchive
        )
        XCTAssertEqual(
            ClipboardInsightService.classify("http://example.com/source.json")?.kind,
            .repoSource
        )
    }
}
