import XCTest
@testable import KlyxSign

final class CatalogBackgroundProcessingTests: XCTestCase {
    func testFeedParsingAndMultiSourceMergeDeduplicateOnBundleIDAndSortVersions() throws {
        let older = Data(#"{"name":"Source A","apps":[{"name":"Sample","bundleIdentifier":"org.example.sample","versions":[{"version":"1.9.0","downloadURL":"https://example.com/old.ipa"}]}]}"#.utf8)
        let newer = Data(#"{"name":"Source B","apps":[{"name":"Sample Plus","bundleIdentifier":"ORG.EXAMPLE.SAMPLE","versions":[{"version":"1.10.0","downloadURL":"https://example.com/new.ipa"}]}]}"#.utf8)

        let feeds = try [
            RepositoryCatalogService.parseFeedData(older, sourceID: "a", fallbackName: "A"),
            RepositoryCatalogService.parseFeedData(newer, sourceID: "b", fallbackName: "B")
        ]
        let catalog = RepositoryCatalogService.mergeCatalogFeeds(feeds)

        XCTAssertEqual(catalog.count, 1)
        XCTAssertEqual(catalog[0].bundleIdentifier.lowercased(), "org.example.sample")
        XCTAssertEqual(catalog[0].defaultOffering?.version, "1.10.0")
        XCTAssertEqual(Set(catalog[0].offerings.map(\.sourceID)), ["a", "b"])
    }
}
