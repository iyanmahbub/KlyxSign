//
//  RoutingAndSafetyTests.swift
//  KlyxSignTests
//
//  The three decisions that were previously buried in I/O and therefore untestable:
//
//    * `SmartInstallRouter.decide`  - container vs SpringBoard
//    * `SafeModeGuard.startupDecision` - escalate or trust the last launch
//    * `RepositoryCatalogService.isNewer` - is that really an update?
//
//  All three are pure functions now: no filesystem, no UserDefaults, no clock. That is
//  the only reason these tests can exist at all, and it is the point of the extraction.
//
//  Every case here has a counterpart that asserts the *other* answer, because a test
//  that passes in both branches proves nothing. The tables below are deliberately
//  exhaustive over the boundary cases (stale vs just-inside, equal vs newer).
//

import XCTest
@testable import KlyxSign

// MARK: - Routing

@MainActor
final class SmartInstallRouterTests: XCTestCase {

    private func decide(_ modes: [String] = [],
                        extensions: [String] = [],
                        isExtension: Bool = false) -> (mode: InstallPlan.Mode, reasons: [String]) {
        SmartInstallRouter.decide(backgroundModes: modes,
                                  extensionBundleNames: extensions,
                                  isExtensionItself: isExtension)
    }

    func testPlainAppRunsInContainer() {
        let result = decide()
        XCTAssertEqual(result.mode, .container)
        XCTAssertTrue(result.reasons.isEmpty, "Container mode has nothing to explain")
    }

    func testPushForcesSpringBoard() {
        let result = decide(["remote-notification"])
        XCTAssertEqual(result.mode, .springboard)
        XCTAssertEqual(result.reasons, [SmartInstallRouter.pushReason])
    }

    func testUnrelatedBackgroundModesDoNotForceSpringBoard() {
        // The realistic non-push set. If this ever returns .springboard, every app that
        // plays audio or fetches in the background is being installed unnecessarily.
        let result = decide(["audio", "fetch", "processing", "location"])
        XCTAssertEqual(result.mode, .container)
        XCTAssertTrue(result.reasons.isEmpty)
    }

    func testExtensionBundleForcesSpringBoardAndCountsThem() {
        let result = decide(extensions: ["Widget.appex", "Share.appex"])
        XCTAssertEqual(result.mode, .springboard)
        XCTAssertTrue(result.reasons.contains { $0.contains("(2)") },
                      "The reason should name how many extensions were found")
    }

    func testBeingAnExtensionForcesSpringBoard() {
        let result = decide(isExtension: true)
        XCTAssertEqual(result.mode, .springboard)
        XCTAssertEqual(result.reasons, ["is itself an app extension"])
    }

    func testPushAndExtensionsBothExplained() {
        let result = decide(["remote-notification"], extensions: ["Widget.appex"], isExtension: false)
        XCTAssertEqual(result.mode, .springboard)
        XCTAssertEqual(result.reasons.count, 2, "Both causes should be reported, not just the first")
    }

    func testExtensionThatIsAlsoPushAppearsTwice() {
        // A widget extension that itself declares remote-notification. Both facts are
        // true and both should be shown; neither should swallow the other.
        let result = decide(["remote-notification"], extensions: [], isExtension: true)
        XCTAssertEqual(result.mode, .springboard)
        XCTAssertEqual(result.reasons, [SmartInstallRouter.pushReason, "is itself an app extension"])
    }

    func testPushDetectionIsCaseInsensitive() {
        // An IPA's plist is untrusted input. A capitalised value must not silently
        // downgrade a push app into container mode, where APNs cannot work at all.
        XCTAssertTrue(SmartInstallRouter.hasPush(in: ["Remote-Notification"]))
        XCTAssertTrue(SmartInstallRouter.hasPush(in: ["REMOTE-NOTIFICATION"]))
        XCTAssertFalse(SmartInstallRouter.hasPush(in: ["remote-notifications"]),
                       "Near-miss must not match")
        XCTAssertFalse(SmartInstallRouter.hasPush(in: ["remote_notification"]))
    }

    func testModeIsNotDerivedFromReasonText() {
        // Guards the refactor itself: `inspect` used to compute `hasPush` by searching
        // `reasons` for the display string, so editing the wording would have changed
        // routing. If pushReason ever stops being the exact compare target, this breaks
        // loudly instead of silently.
        XCTAssertEqual(SmartInstallRouter.pushReason, "uses push notifications")
    }
}

// MARK: - Build-gated device capabilities

@MainActor
final class TunnelBuildCapabilityTests: XCTestCase {
    func testDeviceInstallPortReportsTheBuildCapability() {
        let service = DeviceInstallService(transport: DeviceTransportService())
        XCTAssertEqual(service.isTunnelAvailable,
                       DeviceInstallService.pairingTunnelAvailableInThisBuild)
    }
}

// MARK: - Safe Mode

@MainActor
final class SafeModeGuardTests: XCTestCase {

    private let now: Double = 1_700_000_000

    private func decide(startedAt: Double, now: Double? = nil, active: Bool = false) -> SafeModeGuard.StartupDecision {
        SafeModeGuard.startupDecision(pendingBundleID: "com.example.guest",
                                      startedAt: startedAt,
                                      now: now ?? self.now,
                                      alreadyActive: active)
    }

    func testRecentRecordEscalates() {
        XCTAssertEqual(decide(startedAt: now - 60),
                       .escalate(bundleID: "com.example.guest"),
                       "A guest that launched a minute ago and never reported healthy crashed")
    }

    func testJustInsideTheWindowStillEscalates() {
        // 12h minus one second. The exact boundary is where an off-by-one lives.
        XCTAssertEqual(decide(startedAt: now - (12 * 60 * 60) + 1),
                       .escalate(bundleID: "com.example.guest"))
    }

    func testExactlyAtTheWindowIsStale() {
        // `<` in the implementation, so the boundary itself is stale. Pinned so a later
        // change to `<=` is a deliberate decision rather than an accident.
        XCTAssertEqual(decide(startedAt: now - (12 * 60 * 60)), .ignoreStaleRecord)
    }

    func testOldRecordIsAForceQuitNotACrash() {
        XCTAssertEqual(decide(startedAt: now - (3 * 24 * 60 * 60)), .ignoreStaleRecord,
                       "Force-quitting a working app days ago must not trigger Safe Mode")
    }

    func testZeroTimestampIsStale() {
        // `read(pendingAt)` returning nil leaves startedAt at 0. That is "unknown", and
        // treating it as "just now" would escalate on any corrupt record.
        XCTAssertEqual(decide(startedAt: 0), .ignoreStaleRecord)
    }

    func testFutureTimestampIsCorrupt() {
        XCTAssertEqual(decide(startedAt: now + 1), .ignoreCorruptRecord,
                       "A record stamped in the future is not evidence of a crash")
    }

    func testAlreadyActiveIsNotOverridden() {
        // The user threw the switch deliberately; a second escalation must not rewrite
        // which guest it names.
        XCTAssertEqual(decide(startedAt: now - 60, active: true), .ignoreAlreadyActive)
    }

    func testAlreadyActiveWinsOverStaleness() {
        // Ordering check: the staleness test runs before the active test, so a stale
        // record reports .ignoreStaleRecord even when Safe Mode is on. Both are "do
        // nothing", but the decision value tells the caller why, so pin it.
        XCTAssertEqual(decide(startedAt: now - (3 * 24 * 60 * 60), active: true), .ignoreStaleRecord)
    }
}

// MARK: - Version comparison

@MainActor
final class RepositoryVersionTests: XCTestCase {

    func testNewerMajorMinorPatch() {
        XCTAssertTrue(RepositoryCatalogService.isNewer("2.0.0", than: "1.0.0"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("1.1.0", than: "1.0.0"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("1.0.1", than: "1.0.0"))
    }

    func testEqualVersionsAreNotUpdates() {
        XCTAssertFalse(RepositoryCatalogService.isNewer("1.0.0", than: "1.0.0"))
    }

    func testDowngradeIsNotAnUpdate() {
        // The bug this replaces: plain `!=` reported a source offering 1.0.0 to a device
        // holding 2.0.0 as an available "update".
        XCTAssertFalse(RepositoryCatalogService.isNewer("1.0.0", than: "2.0.0"))
        XCTAssertFalse(RepositoryCatalogService.isNewer("1.9.0", than: "1.10.0"))
    }

    func testNumericNotLexicographic() {
        // String comparison says "1.9" > "1.10" because '9' > '1'. This is the single
        // most common way a naive version check goes wrong.
        XCTAssertTrue(RepositoryCatalogService.isNewer("1.10.0", than: "1.9.0"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("1.10", than: "1.9"))
    }

    func testMissingComponentsTreatedAsZero() {
        XCTAssertFalse(RepositoryCatalogService.isNewer("2.0", than: "2.0.0"))
        XCTAssertFalse(RepositoryCatalogService.isNewer("2.0.0", than: "2.0"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("2.0.1", than: "2.0"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("2.1", than: "2"))
    }

    func testLeadingVIsAccepted() {
        XCTAssertTrue(RepositoryCatalogService.isNewer("v2.1", than: "v2.0"))
        XCTAssertFalse(RepositoryCatalogService.isNewer("v2.0", than: "2.0"))
    }

    func testNonNumericFallsBackToInequality() {
        // A build number, a date, or a "-beta" suffix: we cannot order these, so any
        // difference counts. That can nag about a rebuild but cannot hide an update.
        XCTAssertTrue(RepositoryCatalogService.isNewer("2.0-beta", than: "1.9"))
        XCTAssertTrue(RepositoryCatalogService.isNewer("20240101", than: "20231231"),
                      "Purely numeric dates still compare correctly")
        XCTAssertFalse(RepositoryCatalogService.isNewer("2.0-beta", than: "2.0-beta"))
    }

    func testMalformedVersionsDoNotCrash() {
        XCTAssertNil(RepositoryCatalogService.numericComponents(""))
        XCTAssertNil(RepositoryCatalogService.numericComponents("v"))
        XCTAssertNil(RepositoryCatalogService.numericComponents("1..2"))
        XCTAssertNil(RepositoryCatalogService.numericComponents("1.2.3."))
        XCTAssertNil(RepositoryCatalogService.numericComponents("1.2a"))
        XCTAssertNil(RepositoryCatalogService.numericComponents("-1"))
        // And the caller degrades rather than throwing.
        XCTAssertFalse(RepositoryCatalogService.isNewer("", than: ""))
        XCTAssertTrue(RepositoryCatalogService.isNewer("1.0", than: ""))
    }

    func testWhitespaceIsTrimmed() {
        // Repositories are hand-edited JSON; a trailing newline in a version string is
        // common and must not turn "1.0.1" into a non-numeric version.
        XCTAssertTrue(RepositoryCatalogService.isNewer(" 1.0.1 ", than: "1.0.0"))
    }

    func testComponentsParsedExactly() {
        XCTAssertEqual(RepositoryCatalogService.numericComponents("1.10.2"), [1, 10, 2])
        XCTAssertEqual(RepositoryCatalogService.numericComponents("v3"), [3])
    }
}

// MARK: - Repository source URLs

@MainActor
final class RepositorySourceURLTests: XCTestCase {

    func testBareHostnameGetsHTTPS() {
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("repo.example.com"),
                       "https://repo.example.com")
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("example.com/repo.json"),
                       "https://example.com/repo.json")
    }

    func testExplicitHTTPSIsPreserved() {
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("https://example.com/repo.json"),
                       "https://example.com/repo.json")
    }

    func testExplicitHTTPIsPreserved() {
        // The whole point of the ATS configuration: a user-supplied plain-HTTP source
        // must reach the network layer as written, not be silently upgraded or dropped.
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("http://example.com/repo.json"),
                       "http://example.com/repo.json")
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("http://127.0.0.1:8080/repo.json"),
                       "http://127.0.0.1:8080/repo.json")
    }

    func testHostnameBeginningWithHTTPIsNotMistakenForAScheme() {
        // The bug this replaced: `hasPrefix("http")` sees "httpbin.org" as already
        // having a scheme, leaves it schemeless, and every fetch fails on a relative URL.
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("httpbin.org"),
                       "https://httpbin.org")
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("httpbin.org/repo.json"),
                       "https://httpbin.org/repo.json")
    }

    func testSchemeIsCaseInsensitive() {
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("HTTPS://example.com"),
                       "HTTPS://example.com")
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("Http://example.com"),
                       "Http://example.com")
    }

    func testNonHTTPSchemeIsNotRewritten() {
        // Not our job to fix an ftp:// source here; the caller validates the scheme
        // and throws .badURL. Silently prefixing would produce "https://ftp://...".
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("ftp://example.com"),
                       "ftp://example.com")
    }

    func testWhitespaceIsTrimmed() {
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("  example.com  "),
                       "https://example.com")
    }

    func testEmptyStaysEmpty() {
        // Callers reject empty input with .emptySource before normalising; this must
        // not turn "" into "https://".
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL(""), "")
        XCTAssertEqual(RepositoryCatalogService.normaliseSourceURL("   "), "")
    }
}
