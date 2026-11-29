//
//  ProfileLensTests.swift
//  KlyxSignTests
//
//  Drives the "look inside" lens with fixture bytes: an Info.plist summary, the
//  .mobileprovision peel, the router's provisioning note, and the source-route
//  URL validation. Everything here is Foundation-only by design -- if these
//  tests ever need a device, the port has leaked.
//

import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class ProfileLensTests: XCTestCase {

    private let lens = ProfileLensService()

    // MARK: - Fixtures

    private func plistData(_ dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
    }

    /// A .mobileprovision-shaped blob: CMS-ish wrapper bytes with the profile's
    /// XML plist stored verbatim inside, exactly where a real one keeps it.
    private func profileBlob(_ dict: [String: Any]) throws -> Data {
        var blob = Data([0x30, 0x82, 0x0A, 0x0B, 0x06, 0x09, 0x2A, 0x86])
        blob.append(try plistData(dict))
        blob.append(Data([0x00, 0x01, 0x02, 0x03]))
        return blob
    }

    private func makeApp(embeddedProfile: Data?) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ProfileLensTests-\(UUID().uuidString)", isDirectory: true)
        let app = dir.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let info: [String: Any] = [
            "CFBundleIdentifier": "com.example.fixture",
            "CFBundleDisplayName": "Fixture",
            "CFBundleShortVersionString": "2.1",
            "MinimumOSVersion": "16.0",
            "LSRequiresIPhoneOS": true,
            "UIDeviceFamily": [1, 2]
        ]
        try plistData(info).write(to: app.appendingPathComponent("Info.plist"))
        if let embeddedProfile {
            try embeddedProfile.write(to: app.appendingPathComponent("embedded.mobileprovision"))
        }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: dir)
        }
        return app
    }

    // MARK: - Info.plist lens

    func testInfoPlistSummaryReadsTheFacts() throws {
        let data = try plistData([
            "CFBundleIdentifier": "com.example.app",
            "CFBundleDisplayName": "Example",
            "CFBundleShortVersionString": "1.2.3",
            "MinimumOSVersion": "17.0",
            "LSRequiresIPhoneOS": true,
            "UIDeviceFamily": [1]
        ])
        let summary = try XCTUnwrap(lens.summary(fromInfoPlist: data))
        XCTAssertEqual(summary.bundleID, "com.example.app")
        XCTAssertEqual(summary.displayName, "Example")
        XCTAssertEqual(summary.version, "1.2.3")
        XCTAssertEqual(summary.minimumOS, "17.0")
        XCTAssertTrue(summary.requiresiPhone)
        XCTAssertEqual(summary.deviceFamilies, ["1"])
    }

    func testInfoPlistSummaryFallsBackToBundleNameAndVersion() throws {
        let data = try plistData([
            "CFBundleIdentifier": "com.example.app",
            "CFBundleName": "Fallback",
            "CFBundleVersion": "9"
        ])
        let summary = try XCTUnwrap(lens.summary(fromInfoPlist: data))
        XCTAssertEqual(summary.displayName, "Fallback")
        XCTAssertEqual(summary.version, "9")
        XCTAssertEqual(summary.minimumOS, "")
    }

    func testInfoPlistSummaryRejectsGarbage() {
        XCTAssertNil(lens.summary(fromInfoPlist: Data("not a plist".utf8)))
    }

    // MARK: - Provisioning peel

    func testProvisioningSummaryPeelsTheEncapsulatedPlist() throws {
        let expiry = Date(timeIntervalSinceNow: 60 * 60 * 24 * 30)
        let blob = try profileBlob([
            "Name": "Klyx Dev",
            "TeamName": "Example Team",
            "TeamIdentifier": ["ABCDE12345"],
            "AppIDName": "KlyxSign",
            "ExpirationDate": expiry,
            "Entitlements": [
                "application-identifier": "ABCDE12345.com.example.app",
                "get-task-allow": true
            ]
        ])
        let summary = try XCTUnwrap(lens.summary(fromProvisioning: blob))
        XCTAssertEqual(summary.name, "Klyx Dev")
        XCTAssertEqual(summary.teamName, "Example Team")
        XCTAssertEqual(summary.appIDName, "KlyxSign")
        XCTAssertEqual(summary.entitlementKeys, ["application-identifier", "get-task-allow"])
        XCTAssertEqual(summary.expiresAt?.timeIntervalSince1970 ?? 0,
                       expiry.timeIntervalSince1970, accuracy: 1)
        XCTAssertFalse(summary.isExpired(now: .distantPast))
    }

    func testProvisioningSummaryReportsExpiry() throws {
        let expiry = Date(timeIntervalSinceNow: -60)
        let blob = try profileBlob([
            "Name": "Old",
            "TeamName": "T",
            "ExpirationDate": expiry
        ])
        let summary = try XCTUnwrap(lens.summary(fromProvisioning: blob))
        XCTAssertTrue(summary.isExpired())
    }

    func testProvisioningPeelRejectsACorruptBlob() {
        XCTAssertNil(lens.summary(fromProvisioning: Data([0x30, 0x82, 0xFF])))
        XCTAssertNil(ProfileLensService.peelPlist(from: Data()))
    }

    // MARK: - Router note

    func testRouterNotesAnExpiredEmbeddedProfile() throws {
        let blob = try profileBlob([
            "Name": "Stale Profile",
            "TeamName": "Example Team",
            "ExpirationDate": Date(timeIntervalSinceNow: -60 * 60)
        ])
        let app = try makeApp(embeddedProfile: blob)
        let plan = try SmartInstallRouter.inspect(appBundle: app)
        let note = try XCTUnwrap(plan.provisioningNote)
        XCTAssertTrue(note.contains("Stale Profile"))
        XCTAssertTrue(note.contains("expired"))
    }

    func testRouterNotesAValidEmbeddedProfile() throws {
        let blob = try profileBlob([
            "Name": "Good Profile",
            "TeamName": "Example Team",
            "ExpirationDate": Date(timeIntervalSinceNow: 60 * 60 * 24)
        ])
        let app = try makeApp(embeddedProfile: blob)
        let plan = try SmartInstallRouter.inspect(appBundle: app)
        let note = try XCTUnwrap(plan.provisioningNote)
        XCTAssertTrue(note.contains("Good Profile"))
        XCTAssertTrue(note.contains("valid until"))
    }

    func testRouterSaysNothingWithoutAProfile() throws {
        let app = try makeApp(embeddedProfile: nil)
        let plan = try SmartInstallRouter.inspect(appBundle: app)
        XCTAssertNil(plan.provisioningNote)
    }

    // MARK: - Source route validation

    func testSourceLinkAcceptsWebURLs() {
        XCTAssertEqual(KlyxDeepLink.sourceLinkTarget("https://example.com/source.json"),
                       "https://example.com/source.json")
        XCTAssertEqual(KlyxDeepLink.sourceLinkTarget(" http://example.com/s.json "),
                       "http://example.com/s.json")
    }

    func testSourceLinkRejectsEverythingElse() {
        XCTAssertNil(KlyxDeepLink.sourceLinkTarget("file:///etc/passwd"))
        XCTAssertNil(KlyxDeepLink.sourceLinkTarget("klyxsign://tab/library"))
        XCTAssertNil(KlyxDeepLink.sourceLinkTarget(""))
        XCTAssertNil(KlyxDeepLink.sourceLinkTarget("not a url"))
    }
}
