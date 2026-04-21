import XCTest
@testable import KlyxSign

final class SettingsSearchTests: XCTestCase {
    func testSearchIgnoresCaseAndSurroundingWhitespace() {
        XCTAssertTrue(SettingsSearch.matches("  IMPORT  ", keywords: ["import", "p12"]))
        XCTAssertTrue(SettingsSearch.matches(" apple account ", keywords: ["signing & apple account"]))
    }

    func testSearchDoesNotMatchEmptyOrUnrelatedLongQueries() {
        XCTAssertFalse(SettingsSearch.matches(" \n ", keywords: ["import"]))
        XCTAssertFalse(SettingsSearch.matches("import something unrelated", keywords: ["import"]))
        XCTAssertFalse(SettingsSearch.matches("storage", keywords: ["anisette", "endpoint"]))
    }
}
