//
//  RouteFallbackPlannerTests.swift
//  KlyxSignTests
//
//  Policy tests for the Smart Routing sheet's pre-flight fallback actions:
//  transport recovery, the container escape hatch (and the hard rule that a
//  push/extension app must never get it), alternate-identity hints, strip
//  suggestions with override bookkeeping, ordering, and the encrypted-binary
//  short-circuit. Everything runs offline against the pure planner.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class RouteFallbackPlannerTests: XCTestCase {

    // MARK: - Fixtures

    private func makePlan(mode: RouteDecision.Mode,
                          requireTunnel: Bool = false,
                          hasPush: Bool = false) -> RouteDecision {
        RouteDecision(
            mode: mode,
            input: ReviewedIPA(url: URL(fileURLWithPath: "/tmp/fixture.ipa"), sha256: Data([0xAB])),
            requireTunnel: requireTunnel,
            displayName: "Fixture App",
            bundleID: "com.example.fixture",
            version: "1.0",
            hasPush: hasPush,
            hasExtensions: false,
            reasons: []
        )
    }

    private func makeReport(
        encrypted: Bool = false,
        appExtensions: [String] = [],
        watchApps: [String] = [],
        appGroups: [String] = [],
        missingAppGroups: [String] = [],
        certificateIssues: [String] = [],
        hasSelectedCertificate: Bool = true,
        isExpired: Bool = false
    ) -> IPAPreflightReport {
        let encryption = BinaryEncryptionSummary(
            isEncrypted: encrypted,
            cryptIDs: encrypted ? [1] : [0],
            executableName: "FixtureApp"
        )
        let nested = NestedTargetsInventory(
            appExtensions: appExtensions,
            watchApps: watchApps,
            appGroups: appGroups
        )
        let compatibility = CertificateCompatibilityReport(
            hasSelectedCertificate: hasSelectedCertificate,
            bundleIDMatches: true,
            deviceUDIDIncluded: true,
            isExpired: isExpired,
            grantedAppGroups: [],
            missingAppGroups: missingAppGroups,
            issues: certificateIssues
        )
        return IPAPreflightReport(
            displayName: "Fixture App",
            bundleID: "com.example.fixture",
            version: "1.0",
            minimumOS: "16.0",
            packageSizeBytes: 1_024,
            architectures: ["arm64"],
            encryption: encryption,
            nestedTargets: nested,
            certificateCompatibility: compatibility
        )
    }

    private func makeContext(
        tunnelAvailable: Bool = true,
        transportMode: InstallTransportMode = .automatic,
        signingReady: Bool = true,
        identityCount: Int = 1,
        overrides: SigningOverrides = .none,
        prefersDeviceInstall: Bool = false
    ) -> RouteFallbackContext {
        RouteFallbackContext(
            tunnelAvailable: tunnelAvailable,
            transportMode: transportMode,
            signingReady: signingReady,
            identityCount: identityCount,
            overrides: overrides,
            prefersDeviceInstall: prefersDeviceInstall
        )
    }

    // MARK: - Hard blockers

    func testEncryptedBinaryOffersNoFallbacks() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let report = makeReport(encrypted: true)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(tunnelAvailable: false, transportMode: .pairingTunnel)
        )
        XCTAssertTrue(actions.isEmpty, "Nothing can un-encrypt a FairPlay binary; no fallback may pretend otherwise")
    }

    func testMissingAuditOffersRecheckOnly() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: nil,
            context: makeContext(tunnelAvailable: false, transportMode: .pairingTunnel)
        )
        XCTAssertEqual(actions, [.recheckRoute])
    }

    // MARK: - Transport recovery

    func testPairingTunnelWithoutTunnelSwitchesToLoopbackOTA() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(tunnelAvailable: false, transportMode: .pairingTunnel)
        )
        XCTAssertEqual(actions.first, .switchTransport(.loopbackOTA))
    }

    func testAutomaticTransportDoesNotNeedASwitch() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(tunnelAvailable: false, transportMode: .automatic)
        )
        XCTAssertFalse(actions.contains(.switchTransport(.loopbackOTA)))
        XCTAssertFalse(actions.contains(.switchTransport(.automatic)))
    }

    func testTransportFallbackRequiresADeviceRoute() {
        let plan = makePlan(mode: .container)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(tunnelAvailable: false, transportMode: .pairingTunnel)
        )
        XCTAssertFalse(actions.contains(.switchTransport(.loopbackOTA)),
                       "A plain container registration delivers nothing over a transport")
    }

    // MARK: - Container escape hatch

    func testContainerEligiblePlanOffersContainerFallbackWhenSigningBlocked() {
        let plan = makePlan(mode: .container)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(signingReady: false, prefersDeviceInstall: true)
        )
        XCTAssertTrue(actions.contains(.useContainerRoute))
    }

    func testSpringBoardPlanNeverOffersContainerFallback() {
        // Push/extension apps are routed to SpringBoard precisely because a
        // container cannot serve those features. This is the hard rule.
        let plan = makePlan(mode: .springboard, hasPush: true)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(signingReady: false, prefersDeviceInstall: true)
        )
        XCTAssertFalse(actions.contains(.useContainerRoute))
    }

    func testContainerPlanWithoutDeviceInstallOffersNoRouteFallback() {
        let plan = makePlan(mode: .container)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(signingReady: false, prefersDeviceInstall: false)
        )
        XCTAssertFalse(actions.contains(.useContainerRoute),
                       "The primary action is already Add to Containers; there is nothing to fall back to")
    }

    func testContainerFallbackNotOfferedWhenSigningIsReady() {
        let plan = makePlan(mode: .container)
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(signingReady: true, prefersDeviceInstall: true)
        )
        XCTAssertFalse(actions.contains(.useContainerRoute))
    }

    // MARK: - Alternate identity

    func testAlternateIdentityNeedsMultipleIdentitiesAndCompatibilityIssues() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let report = makeReport(missingAppGroups: ["group.com.example.shared"])

        let withChoice = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(identityCount: 2)
        )
        XCTAssertTrue(withChoice.contains(.selectDifferentIdentity))

        let alone = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(identityCount: 1)
        )
        XCTAssertFalse(alone.contains(.selectDifferentIdentity),
                       "With a single identity there is nothing to switch to")

        let clean = RouteFallbackPlanner.fallbacks(
            for: plan, report: makeReport(),
            context: makeContext(identityCount: 2)
        )
        XCTAssertFalse(clean.contains(.selectDifferentIdentity),
                       "A passing compatibility report needs no identity change")
    }

    // MARK: - Working-copy strip suggestions

    func testStripActionsCoverEveryUnappliedSuggestion() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let report = makeReport(appExtensions: ["Widget.appex"], watchApps: ["Watch.app"])
        let actions = RouteFallbackPlanner.fallbacks(for: plan, report: report, context: makeContext())

        XCTAssertTrue(actions.contains(.stripComponents(.stripAppExtensions)))
        XCTAssertTrue(actions.contains(.stripComponents(.stripWatchApp)))
        XCTAssertTrue(actions.contains(.applySuggestedOverrides),
                      "Two or more unapplied strips are worth a single apply-all action")
    }

    func testAlreadyAppliedStripsAreNotOfferedAgain() {
        let plan = makePlan(mode: .springboard, hasPush: true)
        let report = makeReport(appExtensions: ["Widget.appex"], watchApps: ["Watch.app"])
        var overrides = SigningOverrides.none
        overrides.enable(.stripAppExtensions)

        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(overrides: overrides)
        )
        XCTAssertFalse(actions.contains(.stripComponents(.stripAppExtensions)))
        XCTAssertTrue(actions.contains(.stripComponents(.stripWatchApp)))
        XCTAssertFalse(actions.contains(.applySuggestedOverrides),
                       "A single remaining strip is clearer as its own one-tap action")
    }

    func testStripsNeedADeviceRoute() {
        let plan = makePlan(mode: .container)
        let report = makeReport(appExtensions: ["Widget.appex"])
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(prefersDeviceInstall: false)
        )
        XCTAssertFalse(actions.contains(where: {
            if case .stripComponents = $0 { return true }
            return false
        }))
    }

    // MARK: - Ordering & action text

    func testOrderIsTransportThenRouteThenIdentityThenStrips() {
        let plan = makePlan(mode: .container)
        let report = makeReport(
            appExtensions: ["Widget.appex"],
            missingAppGroups: ["group.com.example.shared"]
        )
        let actions = RouteFallbackPlanner.fallbacks(
            for: plan, report: report,
            context: makeContext(
                tunnelAvailable: false,
                transportMode: .pairingTunnel,
                signingReady: false,
                identityCount: 2,
                prefersDeviceInstall: true
            )
        )
        XCTAssertEqual(actions.first, .switchTransport(.loopbackOTA))
        XCTAssertTrue(actions.contains(.useContainerRoute))
        let ids = actions.map(\.id)
        if let transportIndex = ids.firstIndex(of: RouteFallbackAction.switchTransport(.loopbackOTA).id),
           let containerIndex = ids.firstIndex(of: RouteFallbackAction.useContainerRoute.id),
           let identityIndex = ids.firstIndex(of: RouteFallbackAction.selectDifferentIdentity.id),
           let stripIndex = ids.firstIndex(of: RouteFallbackAction.stripComponents(.stripAppExtensions).id) {
            XCTAssertTrue(transportIndex < containerIndex)
            XCTAssertTrue(containerIndex < identityIndex)
            XCTAssertTrue(identityIndex < stripIndex)
        } else {
            XCTFail("Expected transport, container, identity and strip actions in one plan")
        }
    }

    func testEveryActionHasActionableTextAndUniqueIDs() {
        let all: [RouteFallbackAction] = [
            .switchTransport(.loopbackOTA),
            .useContainerRoute,
            .selectDifferentIdentity,
            .applySuggestedOverrides,
            .stripComponents(.stripWatchApp),
            .recheckRoute
        ]
        XCTAssertEqual(Set(all.map(\.id)).count, all.count)
        for action in all {
            XCTAssertFalse(action.buttonTitle.isEmpty)
            XCTAssertFalse(action.detail.isEmpty)
            XCTAssertFalse(action.systemImage.isEmpty)
        }
    }
}
