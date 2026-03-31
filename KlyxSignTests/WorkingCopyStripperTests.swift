//
//  WorkingCopyStripperTests.swift
//  KlyxSignTests
//
//  Unit tests verifying per-attempt working-copy stripping (`stripAppExtensions`,
//  `stripWatchApp`, `stripAppGroups`) never mutates the user's original IPA.
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class WorkingCopyStripperTests: XCTestCase {

    private func makeUnencryptedArm64MachO() -> Data {
        var data = Data()
        func appendLE(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        // Minimal 64-bit Mach-O header + LC_ENCRYPTION_INFO_64 (cryptid = 0)
        appendLE(0xFEED_FACF)
        appendLE(0x0100_000C)
        appendLE(0)
        appendLE(2)
        appendLE(1)
        appendLE(24)
        appendLE(0)
        appendLE(0)
        appendLE(0x2C)
        appendLE(24)
        appendLE(0x4000)
        appendLE(0x1000)
        appendLE(0)
        appendLE(0)
        return data
    }

    private func buildSampleIPA(in directory: URL) throws -> URL {
        let fm = FileManager.default
        let staging = directory.appendingPathComponent("source-tree", isDirectory: true)
        let appDir = staging.appendingPathComponent("Payload/StripSample.app", isDirectory: true)
        try fm.createDirectory(at: appDir, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": "org.example.stripsample",
            "CFBundleDisplayName": "Strip Sample",
            "CFBundleShortVersionString": "1.0",
            "MinimumOSVersion": "16.0",
            "CFBundleExecutable": "StripSample"
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: appDir.appendingPathComponent("Info.plist"))
        try makeUnencryptedArm64MachO().write(to: appDir.appendingPathComponent("StripSample"))

        let extDir = appDir.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: extDir.appendingPathComponent("Info.plist"))

        let watchDir = appDir.appendingPathComponent("Watch/Companion.app", isDirectory: true)
        try fm.createDirectory(at: watchDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: watchDir.appendingPathComponent("Info.plist"))

        let xcent: [String: Any] = [
            "com.apple.security.application-groups": ["group.org.example.sync"],
            "get-task-allow": true
        ]
        let xcentData = try PropertyListSerialization.data(fromPropertyList: xcent, format: .xml, options: 0)
        try xcentData.write(to: appDir.appendingPathComponent("archived-expanded-entitlements.xcent"))

        let ipaURL = directory.appendingPathComponent("original.ipa")
        try ArchiveExtractor.createZip(from: staging, to: ipaURL, compressionLevel: 1)
        return ipaURL
    }

    func testAllOverridesStripWorkingCopyWithoutTouchingOriginalIPA() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("stripper-all-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let originalIPA = try buildSampleIPA(in: root)
        let originalBytes = try Data(contentsOf: originalIPA)

        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)

        let overrides = SigningOverrides(
            stripAppExtensions: true,
            stripWatchApp: true,
            stripAppGroups: true
        )
        let prepared = try WorkingCopyStripper.prepareWorkingCopy(
            from: originalIPA,
            into: scratch,
            overrides: overrides
        )

        XCTAssertEqual(prepared.stripResult.removedExtensions, ["PlugIns/Share.appex"])
        XCTAssertEqual(prepared.stripResult.removedWatchApps, ["Watch/Companion.app"])
        XCTAssertEqual(prepared.stripResult.strippedAppGroups, ["group.org.example.sync"])
        XCTAssertFalse(fm.fileExists(atPath: prepared.appBundle.appendingPathComponent("PlugIns").path))
        XCTAssertFalse(fm.fileExists(atPath: prepared.appBundle.appendingPathComponent("Watch").path))

        // Working xcent stripped App Groups while keeping unrelated entitlements
        let workingXcentData = try Data(
            contentsOf: prepared.appBundle.appendingPathComponent("archived-expanded-entitlements.xcent")
        )
        let workingXcent = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: workingXcentData, format: nil) as? [String: Any]
        )
        XCTAssertNil(workingXcent["com.apple.security.application-groups"])
        XCTAssertEqual(workingXcent["get-task-allow"] as? Bool, true)

        // Override entitlements plist for sign.c carries an empty App Groups array
        let overrideURL = try XCTUnwrap(prepared.stripResult.overrideEntitlementsURL)
        let overrideData = try Data(contentsOf: overrideURL)
        let overridePlist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: overrideData, format: nil) as? [String: Any]
        )
        XCTAssertEqual(overridePlist["com.apple.security.application-groups"] as? [String], [])

        // Working copy now passes RoutedArchive structural checks
        let routed = try RoutedArchive(extracted: prepared.tree)
        XCTAssertEqual(routed.plan.bundleID, "org.example.stripsample")
        XCTAssertTrue(routed.declaredAppGroups.isEmpty)

        // Original IPA bytes and contents remain completely untouched
        XCTAssertEqual(try Data(contentsOf: originalIPA), originalBytes)
        let verifyTree = root.appendingPathComponent("verify-original", isDirectory: true)
        _ = try ArchiveSnapshot.extract(originalIPA, into: verifyTree)
        let untouchedApp = try SmartInstallRouter.rootApp(in: verifyTree)
        XCTAssertTrue(fm.fileExists(atPath: untouchedApp.appendingPathComponent("PlugIns/Share.appex").path))
        XCTAssertTrue(fm.fileExists(atPath: untouchedApp.appendingPathComponent("Watch/Companion.app").path))
        XCTAssertEqual(IPAPreflightService.declaredAppGroups(in: untouchedApp), ["group.org.example.sync"])
    }

    func testSelectiveOverrideOnlyStripsRequestedComponent() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("stripper-one-\(UUID().uuidString)")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let originalIPA = try buildSampleIPA(in: root)
        let scratch = root.appendingPathComponent("scratch", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)

        let prepared = try WorkingCopyStripper.prepareWorkingCopy(
            from: originalIPA,
            into: scratch,
            overrides: SigningOverrides(stripAppExtensions: true)
        )

        XCTAssertEqual(prepared.stripResult.removedExtensions, ["PlugIns/Share.appex"])
        XCTAssertTrue(prepared.stripResult.removedWatchApps.isEmpty)
        XCTAssertTrue(prepared.stripResult.strippedAppGroups.isEmpty)
        XCTAssertNil(prepared.stripResult.overrideEntitlementsURL)
        XCTAssertFalse(fm.fileExists(atPath: prepared.appBundle.appendingPathComponent("PlugIns/Share.appex").path))
        XCTAssertTrue(fm.fileExists(atPath: prepared.appBundle.appendingPathComponent("Watch/Companion.app").path))
        XCTAssertEqual(IPAPreflightService.declaredAppGroups(in: prepared.appBundle), ["group.org.example.sync"])
    }

    func testWildcardProfileRewritesOutOfFamilyExtensionIDsWithoutCollisions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nested-id-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Sample.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func writePlist(_ value: [String: Any], to url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
        }

        let sourceRootID = "org.source.sample"
        let targetRootID = "org.target.sample"
        try writePlist(["CFBundleIdentifier": sourceRootID], to: app.appendingPathComponent("Info.plist"))

        let rewrittenExtension = app.appendingPathComponent("PlugIns/ARewrite.appex", isDirectory: true)
        try writePlist([
            "CFBundleIdentifier": "com.vendor.share",
            "WKCompanionAppBundleIdentifier": sourceRootID,
            "NSExtension": ["NSExtensionAttributes": ["WKAppBundleIdentifier": "\(sourceRootID).watch"]]
        ], to: rewrittenExtension.appendingPathComponent("Info.plist"))

        // This ID is already authorized and is deliberately sorted after the
        // extension that would otherwise claim the same generated identifier.
        let authorizedExtension = app.appendingPathComponent("PlugIns/ZKeep.appex", isDirectory: true)
        try writePlist([
            "CFBundleIdentifier": "\(targetRootID).share"
        ], to: authorizedExtension.appendingPathComponent("Info.plist"))
        let sourcePrefixedExtension = app.appendingPathComponent("PlugIns/BRemap.appex", isDirectory: true)
        try writePlist([
            "CFBundleIdentifier": "\(sourceRootID).widget"
        ], to: sourcePrefixedExtension.appendingPathComponent("Info.plist"))

        let changes = try WorkingCopyStripper.rewriteNestedBundleIdentifiers(
            in: app,
            rootBundleID: targetRootID,
            teamID: "TEAM123456",
            profileApplicationIdentifier: "TEAM123456.org.*"
        )
        XCTAssertEqual(changes, [
            "\(sourceRootID).widget → \(targetRootID).widget",
            "com.vendor.share → \(targetRootID).share2"
        ])

        let rootInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(at: app.appendingPathComponent("Info.plist")))
        XCTAssertEqual(rootInfo["CFBundleIdentifier"] as? String, sourceRootID)
        let rewrittenInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: rewrittenExtension.appendingPathComponent("Info.plist")
        ))
        XCTAssertEqual(rewrittenInfo["CFBundleIdentifier"] as? String, "\(targetRootID).share2")
        XCTAssertEqual(rewrittenInfo["WKCompanionAppBundleIdentifier"] as? String, targetRootID)
        let extensionAttributes = try XCTUnwrap(
            (rewrittenInfo["NSExtension"] as? [String: Any])?["NSExtensionAttributes"] as? [String: Any]
        )
        XCTAssertEqual(extensionAttributes["WKAppBundleIdentifier"] as? String, "\(targetRootID).watch")
        let authorizedInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: authorizedExtension.appendingPathComponent("Info.plist")
        ))
        XCTAssertEqual(authorizedInfo["CFBundleIdentifier"] as? String, "\(targetRootID).share")
        let remappedInfo = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: sourcePrefixedExtension.appendingPathComponent("Info.plist")
        ))
        XCTAssertEqual(remappedInfo["CFBundleIdentifier"] as? String, "\(targetRootID).widget")
    }

    func testNestedIdentifierRemappingDoesNotDoublePrefixAlreadyRewrittenTargets() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nested-remap-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Sample.app", isDirectory: true)
        let extensionBundle = app.appendingPathComponent("PlugIns/Share.appex", isDirectory: true)
        try fm.createDirectory(at: extensionBundle, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        func writePlist(_ value: [String: Any], to url: URL) throws {
            let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
            try data.write(to: url, options: .atomic)
        }
        let alreadyRemappedID = "org.example.app.custom.share"
        try writePlist(["CFBundleIdentifier": alreadyRemappedID],
                       to: extensionBundle.appendingPathComponent("Info.plist"))
        try CodeSignerService.remapNestedBundleIdentifiers(
            in: app,
            oldRootID: "org.example.app",
            newRootID: "org.example.app.custom"
        )
        let info = try XCTUnwrap(CodeSignerService.loadPropertyListDict(
            at: extensionBundle.appendingPathComponent("Info.plist")
        ))
        XCTAssertEqual(info["CFBundleIdentifier"] as? String, alreadyRemappedID)
    }

    func testExactProfileDoesNotRewriteNestedExtensionIdentifiers() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("nested-id-explicit-\(UUID().uuidString)")
        let app = root.appendingPathComponent("Sample.app", isDirectory: true)
        try fm.createDirectory(at: app, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleIdentifier": "org.source.sample"],
            format: .xml,
            options: 0
        )
        try data.write(to: app.appendingPathComponent("Info.plist"))

        XCTAssertEqual(try WorkingCopyStripper.rewriteNestedBundleIdentifiers(
            in: app,
            rootBundleID: "org.target.sample",
            teamID: "TEAM123456",
            profileApplicationIdentifier: "TEAM123456.org.target.sample"
        ), [])
    }

    func testProfileTargetRequiresAppGroupsOverrideWhenProfileLacksGroups() throws {
        let leaf = Data([0x01, 0x02, 0x03])
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let profile: [String: Any] = [
            "CreationDate": fixedNow.addingTimeInterval(-3600),
            "ExpirationDate": fixedNow.addingTimeInterval(86_400),
            "TeamIdentifier": ["TEAM123456"],
            "DeveloperCertificates": [leaf],
            "ProvisionedDevices": ["DEVICE-1"],
            "Entitlements": [
                "application-identifier": "TEAM123456.org.example.stripsample",
                "com.apple.developer.team-identifier": "TEAM123456"
            ]
        ]

        let withoutOverride = ProfileTarget(
            bundleID: "org.example.stripsample",
            udid: "DEVICE-1",
            needsPush: false,
            requestedAppGroups: ["group.org.example.sync"],
            stripAppGroups: false
        )
        XCTAssertThrowsError(
            try withoutOverride.validate(profile: profile, leaf: leaf, team: "TEAM123456", now: fixedNow)
        ) { error in
            guard let recovery = error as? SigningRecoveryError,
                  case .missingAppGroups(let groups) = recovery else {
                return XCTFail("Expected missingAppGroups recovery error, got \(error)")
            }
            XCTAssertEqual(groups, ["group.org.example.sync"])
            XCTAssertEqual(recovery.recoveryAction, .stripAppGroups)
        }

        let withOverride = ProfileTarget(
            bundleID: "org.example.stripsample",
            udid: "DEVICE-1",
            needsPush: false,
            requestedAppGroups: ["group.org.example.sync"],
            stripAppGroups: true
        )
        XCTAssertNoThrow(
            try withOverride.validate(profile: profile, leaf: leaf, team: "TEAM123456", now: fixedNow)
        )
    }
}
