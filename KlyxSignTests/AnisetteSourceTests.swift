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

    func testLoginFallbackCandidatesPutConfiguredEndpointFirstAndDeduplicatePresets() throws {
        let candidates = AnisetteSourceService.loginFallbackURLs(
            configuredURLString: "https://ani.iloader.app/"
        )
        XCTAssertEqual(candidates.first?.absoluteString, "https://ani.iloader.app")
        XCTAssertEqual(Set(candidates).count, candidates.count)
        XCTAssertEqual(candidates, AnisettePreset.curated.compactMap {
            AnisetteSourceService.normalizeCommunityURL($0.url)
        })

        let custom = AnisetteSourceService.loginFallbackURLs(
            configuredURLString: "http://custom.example/anisette/v3"
        )
        XCTAssertEqual(custom.first?.absoluteString, "http://custom.example/anisette/v3")
        XCTAssertEqual(custom.count, AnisettePreset.curated.count + 1)
    }

    func testLoginEndpointsNormalizeV3AndClientInfoPaths() throws {
        let base = try XCTUnwrap(URL(string: "https://ani.example/anisette/v3/"))
        XCTAssertEqual(
            AnisetteSourceService.clientInfoEndpoint(for: base).absoluteString,
            "https://ani.example/anisette/v3/client_info"
        )
        XCTAssertEqual(
            AnisetteSourceService.v3Endpoint(for: base).absoluteString,
            "https://ani.example/anisette/v3"
        )

        let clientInfo = try XCTUnwrap(URL(string: "https://ani.example/anisette/v3/client_info"))
        XCTAssertEqual(
            AnisetteSourceService.clientInfoEndpoint(for: clientInfo).absoluteString,
            "https://ani.example/anisette/v3/client_info"
        )
        XCTAssertEqual(
            AnisetteSourceService.v3Endpoint(for: clientInfo).absoluteString,
            "https://ani.example/anisette/v3"
        )
    }

    func testV3HeaderParsingRequiresAllMachineFieldsAndUsesMatchingClientInfo() throws {
        let info = AnisetteClientInfo(
            protocolVersion: "v3",
            clientInfo: "exact-machine-info",
            userAgent: "exact-user-agent"
        )
        let payload: [String: String] = [
            "x-apple-i-md": "md",
            "X-Apple-I-MD-M": "md-m",
            "X-Apple-I-MD-RINFO": "rinfo",
            "X-Apple-I-MD-LU": "lu",
            "X-Apple-I-SRL-NO": "serial"
        ]
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        let headers = try XCTUnwrap(AnisetteSourceService.parseV3Headers(from: bytes, clientInfo: info))
        XCTAssertEqual(headers["X-Apple-I-MD"], "md")
        XCTAssertEqual(headers["X-Apple-I-MD-M"], "md-m")
        XCTAssertEqual(headers["X-Mme-Client-Info"], "exact-machine-info")
        XCTAssertEqual(headers["User-Agent"], "exact-user-agent")

        var incomplete = payload
        incomplete.removeValue(forKey: "X-Apple-I-MD-LU")
        XCTAssertNil(AnisetteSourceService.parseV3Headers(
            from: try JSONSerialization.data(withJSONObject: incomplete),
            clientInfo: info
        ))
        var blank = payload
        blank["x-apple-i-md"] = "  "
        XCTAssertNil(AnisetteSourceService.parseV3Headers(
            from: try JSONSerialization.data(withJSONObject: blank),
            clientInfo: info
        ))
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
