import KlyxShared
import XCTest
@testable import KlyxSign

final class CatalogBackgroundProcessingTests: XCTestCase {
    func testIdenticalSHA256OfferingsCollapseAcrossMirrorsButKeepSourceAttribution() throws {
        let digest = String(repeating: "ab", count: 32)
        let feedA = Data("""
        {"name":"Source A","apps":[{"name":"Sample","bundleIdentifier":"org.example.sample","versions":[{"version":"2.0.0","downloadURL":"https://a.example/app.ipa","sha256":"SHA256:\(digest.uppercased())"}]}]}
        """.utf8)
        let feedB = Data("""
        {"name":"Source B","apps":[{"name":"Sample mirror","bundleIdentifier":"ORG.EXAMPLE.SAMPLE","versions":[{"version":"2.1.0","downloadURL":"https://b.example/app-v2.1.0.ipa","sha256":"\(digest)"}]}]}
        """.utf8)

        let merged = RepositoryCatalogService.mergeCatalogFeeds([
            try RepositoryCatalogService.parseFeedData(feedA, sourceID: "a", fallbackName: "A"),
            try RepositoryCatalogService.parseFeedData(feedB, sourceID: "b", fallbackName: "B")
        ])

        let entry = try XCTUnwrap(merged.first)
        XCTAssertEqual(entry.offerings.count, 1, "Matching publisher checksums identify the same artifact across mirrors.")
        XCTAssertEqual(entry.defaultOffering?.version, "2.1.0", "The highest-ranked mirror supplies the primary metadata.")
        XCTAssertEqual(entry.defaultOffering?.sha256, digest)
        XCTAssertEqual(entry.sourceCount, 2)
        XCTAssertEqual(Set(entry.sourceNames), Set(["Source A", "Source B"]))
        XCTAssertEqual(Set(entry.defaultOffering?.allSources.map(\.id) ?? []), Set(["a", "b"]))
    }

    func testOlderOfferingPayloadDecodesWithoutMirrorMetadata() throws {
        let data = Data(#"{"id":"a|app|1.0|https://example.com/app.ipa","sourceID":"a","sourceName":"Source A","version":"1.0","releaseDate":"","sizeBytes":0,"downloadURL":"https://example.com/app.ipa","releaseNotes":""}"#.utf8)
        let offering = try JSONDecoder().decode(CatalogAppOffering.self, from: data)

        XCTAssertTrue(offering.alternateSources.isEmpty)
        XCTAssertEqual(offering.allSources, [CatalogOfferingSource(id: "a", name: "Source A")])
    }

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
