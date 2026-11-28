//
//  RepositoryUpdateTests.swift
//  KlyxSignTests
//
//  `RepositoryCatalogService.findUpdates(installed:available:)` is the whole update
//  policy as a pure function, extracted from checkForUpdates so it can be pinned
//  here without network or disk. The rules under test: a candidate must come from a
//  source with the same name (all such sources are consulted), must be strictly
//  newer (never a downgrade), and multiple newer builds collapse to the newest.
//

import XCTest
@testable import KlyxSign

@MainActor
final class RepositoryUpdateTests: XCTestCase {

    private typealias InstalledRef = RepositoryCatalogService.InstalledRef
    private typealias AvailableRef = RepositoryCatalogService.AvailableRef

    private func installed(_ bundleID: String, _ version: String, source: String) -> InstalledRef {
        InstalledRef(bundleID: bundleID, version: version, sourceName: source)
    }

    private func offer(_ id: String, _ bundleID: String, _ version: String, source: String) -> AvailableRef {
        AvailableRef(id: id, name: "App", bundleID: bundleID, version: version, sourceName: source)
    }

    func testNoSourcesYieldsNothing() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0", source: "Repo")],
            available: [])
        XCTAssertEqual(result.checked, 0)
        XCTAssertTrue(result.updates.isEmpty)
    }

    func testStrictlyNewerBuildIsAnUpdate() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0", source: "Repo")],
            available: [offer("r1", "com.example.a", "1.0.1", source: "Repo")])
        XCTAssertEqual(result.checked, 1)
        XCTAssertEqual(result.updates.count, 1)
        XCTAssertEqual(result.updates.first?.version, "1.0.1")
    }

    func testEqualBuildIsNotAnUpdate() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0.1", source: "Repo")],
            available: [offer("r1", "com.example.a", "1.0.1", source: "Repo")])
        XCTAssertTrue(result.updates.isEmpty)
    }

    func testOlderBuildIsNeverOfferedAsAnUpdate() {
        // The regression this guards: the old check used `candidate.version !=
        // installed.version`, so a repo carrying an older build advertised it as an
        // "update" and the re-sign flow could silently downgrade the user.
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.2.0", source: "Repo")],
            available: [offer("r1", "com.example.a", "1.1.9", source: "Repo")])
        XCTAssertTrue(result.updates.isEmpty, "a downgrade must never be offered")
    }

    func testSeveralNewerBuildsCollapseToTheNewest() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0", source: "Repo")],
            available: [
                offer("r1", "com.example.a", "1.0.1", source: "Repo"),
                offer("r2", "com.example.a", "1.0.2", source: "Repo"),
                offer("r3", "com.example.a", "1.0.9", source: "Repo")
            ])
        XCTAssertEqual(result.checked, 3)
        XCTAssertEqual(result.updates.count, 1)
        XCTAssertEqual(result.updates.first?.version, "1.0.9")
    }

    func testAllSameNamedSourcesAreConsulted() {
        // Two sources happen to share a name; the one carrying the newer build must
        // still be seen, and the sources are not conflated beyond their name.
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0", source: "Repo")],
            available: [
                offer("x1", "com.example.a", "1.0.0", source: "Other"),
                offer("x2", "com.example.a", "1.0.5", source: "Repo"),
                offer("x3", "com.example.a", "1.0.1", source: "Repo")
            ])
        XCTAssertEqual(result.updates.count, 1)
        XCTAssertEqual(result.updates.first?.version, "1.0.5")
    }

    func testDifferentlyNamedSourceIsNotMatched() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [installed("com.example.a", "1.0", source: "Repo")],
            available: [offer("r1", "com.example.a", "9.9", source: "Different")])
        XCTAssertTrue(result.updates.isEmpty, "apps installed from one source do not track another")
    }

    func testEachInstalledAppIsCheckedIndependently() {
        let result = RepositoryCatalogService.findUpdates(
            installed: [
                installed("com.example.a", "1.0", source: "Repo"),
                installed("com.example.b", "2.0", source: "Repo")
            ],
            available: [
                offer("r1", "com.example.a", "1.1", source: "Repo"),
                offer("r2", "com.example.b", "2.0", source: "Repo")
            ])
        XCTAssertEqual(result.checked, 2)
        XCTAssertEqual(result.updates.count, 1)
        XCTAssertEqual(result.updates.first?.bundleID, "com.example.a")
    }
}
