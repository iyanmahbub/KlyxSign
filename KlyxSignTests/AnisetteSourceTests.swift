//
//  AnisetteSourceTests.swift
//  KlyxSignTests
//
//  Unit tests for `AnisetteSource` fallback chain ordering, `/v3/client_info`
//  parsing, GrandSlam header alignment, and reachability health probes.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class AnisetteSourceTests: XCTestCase {

    func testFallbackChainOrderingForAutomaticAndExplicitModes() throws {
        let autoChain = AnisetteSourceService.resolveFallbackChain(
            for: .automatic(communityURL: "https://ani.iloader.app", localHost: "192.168.1.50")
        )
        XCTAssertEqual(autoChain, [
            .communityServer(try XCTUnwrap(URL(string: "https://ani.iloader.app"))),
            .localAltServer(try XCTUnwrap(URL(string: "http://192.168.1.50:6969"))),
            .onDevice
        ])

        let discoveredChain = AnisetteSourceService.resolveFallbackChain(
            for: .automatic(communityURL: "", localHost: ""),
            discoveredLocalHosts: ["macbook.local:6969"]
        )
        XCTAssertEqual(discoveredChain, [
            .communityServer(try XCTUnwrap(URL(string: AnisettePreset.defaultURL))),
            .localAltServer(try XCTUnwrap(URL(string: "http://macbook.local:6969"))),
            .onDevice
        ])

        let communityChain = AnisetteSourceService.resolveFallbackChain(
            for: .communityServer(url: "mac-ani.jkcoxson.com/")
        )
        XCTAssertEqual(communityChain, [
            .communityServer(try XCTUnwrap(URL(string: "https://mac-ani.jkcoxson.com")))
        ])

        let customPortAltServer = AnisetteSourceService.resolveFallbackChain(
            for: .localAltServer(host: "192.168.1.50:7000")
        )
        XCTAssertEqual(customPortAltServer, [
            .localAltServer(try XCTUnwrap(URL(string: "http://192.168.1.50:7000")))
        ])

        let onDeviceChain = AnisetteSourceService.resolveFallbackChain(for: .onDevice)
        XCTAssertEqual(onDeviceChain, [.onDevice])
    }

    func testClientInfoParsingAndGrandSlamHeaderAlignment() throws {
        let payload = """
        {
          "protocol_version": "v3",
          "client_info": "<MacBookPro16,1> <Mac OS X;14.5;23F79> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
          "user_agent": "akd/1.0 CFNetwork/1496.0.7 Darwin/23.5.0"
        }
        """
        let parsed = try XCTUnwrap(AnisetteSourceService.parseClientInfo(from: Data(payload.utf8)))
        XCTAssertEqual(parsed.protocolVersion, "v3")
        XCTAssertTrue(parsed.isMacClient)
        XCTAssertEqual(parsed.userAgent, "akd/1.0 CFNetwork/1496.0.7 Darwin/23.5.0")

        // When user_agent is omitted, derive an aligned akd/1.0 User-Agent
        let partialPayload = """
        {
          "client_info": "<MacBookPro16,1> <Mac OS X;14.5;23F79> <com.apple.AuthKit/1 (com.apple.akd/1.0)>"
        }
        """
        let partial = try XCTUnwrap(AnisetteSourceService.parseClientInfo(from: Data(partialPayload.utf8)))
        XCTAssertEqual(partial.protocolVersion, "v3")
        XCTAssertEqual(partial.userAgent, AnisetteClientInfo.defaultUserAgent)

        // Default alignment falls back to com.apple.akd/1.0 headers
        let defaults = AnisetteSourceService.alignedHeaders(from: nil)
        XCTAssertTrue(defaults.clientInfo.contains("com.apple.akd/1.0"))
        XCTAssertTrue(defaults.userAgent.hasPrefix("akd/1.0"))

        // Invalid payloads return nil
        XCTAssertNil(AnisetteSourceService.parseClientInfo(from: Data("not-json".utf8)))
        XCTAssertNil(AnisetteSourceService.parseClientInfo(from: Data("{\"protocol_version\":\"v3\"}".utf8)))
    }

    @MainActor
    func testHealthProbeFallsBackToReachableEndpointAndPersistsSource() async throws {
        let savedSettings = AppState.shared.settings
        defer { AppState.shared.settings = savedSettings }

        let suiteName = "org.klyx.tests.anisette.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let validJSON = Data(
            """
            {
              "protocol_version": "v3",
              "client_info": "<MacBookPro16,1> <Mac OS X;14.5;23F79> <com.apple.AuthKit/1 (com.apple.akd/1.0)>",
              "user_agent": "akd/1.0 CFNetwork/1496.0.7 Darwin/23.5.0"
            }
            """.utf8
        )

        let service = AnisetteSourceService(
            defaults: defaults,
            isOnDeviceSupported: false
        ) { url in
            if url.host == "ani.iloader.app" {
                return (Data(), 503)
            }
            return (validJSON, 200)
        }

        let source = AnisetteSource.automatic(
            communityURL: "https://ani.iloader.app",
            localHost: "192.168.1.50:6969"
        )
        service.setSource(source)

        // Verify persistence across a new instance
        let reloaded = AnisetteSourceService(defaults: defaults, isOnDeviceSupported: false)
        XCTAssertEqual(reloaded.currentSource, source)

        // Probe falls back from HTTP 503 community server to reachable LAN AltServer
        let report = await service.testSource(source)
        XCTAssertTrue(report.isReachable)
        XCTAssertEqual(report.statusLabel, "Reachable")
        XCTAssertEqual(report.resolvedEndpoint, "http://192.168.1.50:6969")
        XCTAssertNotNil(report.latencyMilliseconds)
        XCTAssertEqual(report.clientInfo?.isMacClient, true)
    }

    @MainActor
    func testHealthProbeReportsSanitizedUnreachableDiagnostics() async throws {
        let suiteName = "org.klyx.tests.anisette.fail.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let service = AnisetteSourceService(
            defaults: defaults,
            isOnDeviceSupported: false
        ) { _ in
            throw URLError(.timedOut)
        }

        let report = await service.testSource(.communityServer(url: "https://ani.iloader.app"))
        XCTAssertFalse(report.isReachable)
        XCTAssertEqual(report.statusLabel, "Unreachable")
        XCTAssertNil(report.latencyMilliseconds)
        XCTAssertTrue(report.detail.contains("timed out"))
    }
}
