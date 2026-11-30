//
//  IPAPreflightTests.swift
//  KlyxSignTests
//
//  Unit tests for Pre-Flight IPA Audit (`MachOInspector`, `IPAPreflightService`,
//  `IPAPreflightReport`, and `RoutedArchive` structured recovery errors).
//

import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

final class IPAPreflightTests: XCTestCase {

    // MARK: - Mach-O fixture builders

    private func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendUInt32BE(_ value: UInt32, to data: inout Data) {
        var big = value.bigEndian
        withUnsafeBytes(of: &big) { data.append(contentsOf: $0) }
    }

    /// Synthesizes a minimal valid 64-bit little-endian Mach-O binary with optional
    /// `LC_ENCRYPTION_INFO_64` and embedded `LC_CODE_SIGNATURE` XML entitlements.
    private func makeMachO64(cpuType: UInt32 = 0x0100_000C,
                             cryptID: UInt32 = 0,
                             appGroups: [String] = []) throws -> Data {
        var loadCommands = Data()
        var commandCount: UInt32 = 0

        // LC_ENCRYPTION_INFO_64 (cmd = 0x2C, cmdsize = 24)
        var encCmd = Data()
        appendUInt32LE(0x2C, to: &encCmd)
        appendUInt32LE(24, to: &encCmd)
        appendUInt32LE(0x4000, to: &encCmd)
        appendUInt32LE(0x1000, to: &encCmd)
        appendUInt32LE(cryptID, to: &encCmd)
        appendUInt32LE(0, to: &encCmd)
        loadCommands.append(encCmd)
        commandCount += 1

        var signaturePayload = Data()
        if !appGroups.isEmpty {
            let entitlementsDict: [String: Any] = [
                "com.apple.security.application-groups": appGroups
            ]
            let xml = try PropertyListSerialization.data(
                fromPropertyList: entitlementsDict,
                format: .xml,
                options: 0
            )
            // Embedded entitlement blob (magic 0xFADE7171 + length + XML bytes)
            var entBlob = Data()
            appendUInt32BE(0xFADE_7171, to: &entBlob)
            appendUInt32BE(UInt32(8 + xml.count), to: &entBlob)
            entBlob.append(xml)

            // SuperBlob header (magic 0xFADE0CC0, total length, count = 1, slot = 5, offset = 20)
            let superLength = UInt32(20 + entBlob.count)
            appendUInt32BE(0xFADE_0CC0, to: &signaturePayload)
            appendUInt32BE(superLength, to: &signaturePayload)
            appendUInt32BE(1, to: &signaturePayload)
            appendUInt32BE(5, to: &signaturePayload)
            appendUInt32BE(20, to: &signaturePayload)
            signaturePayload.append(entBlob)

            // LC_CODE_SIGNATURE (cmd = 0x1D, cmdsize = 16)
            let sigOffset = UInt32(32 + loadCommands.count + 16)
            var sigCmd = Data()
            appendUInt32LE(0x1D, to: &sigCmd)
            appendUInt32LE(16, to: &sigCmd)
            appendUInt32LE(sigOffset, to: &sigCmd)
            appendUInt32LE(UInt32(signaturePayload.count), to: &sigCmd)
            loadCommands.append(sigCmd)
            commandCount += 1
        }

        // 64-bit Mach-O header (32 bytes)
        var binary = Data()
        appendUInt32LE(0xFEED_FACF, to: &binary)
        appendUInt32LE(cpuType, to: &binary)
        appendUInt32LE(0, to: &binary)
        appendUInt32LE(2, to: &binary)
        appendUInt32LE(commandCount, to: &binary)
        appendUInt32LE(UInt32(loadCommands.count), to: &binary)
        appendUInt32LE(0, to: &binary)
        appendUInt32LE(0, to: &binary)
        binary.append(loadCommands)
        binary.append(signaturePayload)
        return binary
    }

    private func makeFatMachO(slices: [(cpuType: UInt32, data: Data)]) -> Data {
        let headerSize = 8 + slices.count * 20
        var fat = Data()
        appendUInt32BE(0xCAFE_BABE, to: &fat)
        appendUInt32BE(UInt32(slices.count), to: &fat)

        var currentOffset = headerSize
        for slice in slices {
            appendUInt32BE(slice.cpuType, to: &fat)
            appendUInt32BE(0, to: &fat)
            appendUInt32BE(UInt32(currentOffset), to: &fat)
            appendUInt32BE(UInt32(slice.data.count), to: &fat)
            appendUInt32BE(0, to: &fat)
            currentOffset += slice.data.count
        }
        for slice in slices {
            fat.append(slice.data)
        }
        return fat
    }

    private func makeAppBundle(in root: URL,
                               bundleID: String = "org.example.audit",
                               executable: String = "AuditApp",
                               machO: Data,
                               appExtensions: [String] = [],
                               watchApps: [String] = [],
                               xcentAppGroups: [String] = []) throws -> URL {
        let fm = FileManager.default
        let appURL = root.appendingPathComponent("Payload/AuditApp.app", isDirectory: true)
        try fm.createDirectory(at: appURL, withIntermediateDirectories: true)

        let infoPlist: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": "Audit Sample",
            "CFBundleShortVersionString": "2.4.1",
            "MinimumOSVersion": "16.0",
            "CFBundleExecutable": executable
        ]
        let infoData = try PropertyListSerialization.data(fromPropertyList: infoPlist, format: .xml, options: 0)
        try infoData.write(to: appURL.appendingPathComponent("Info.plist"))
        try machO.write(to: appURL.appendingPathComponent(executable))

        for extName in appExtensions {
            let extURL = appURL.appendingPathComponent("PlugIns/\(extName)", isDirectory: true)
            try fm.createDirectory(at: extURL, withIntermediateDirectories: true)
        }
        for watchName in watchApps {
            let watchURL = appURL.appendingPathComponent("Watch/\(watchName)", isDirectory: true)
            try fm.createDirectory(at: watchURL, withIntermediateDirectories: true)
        }
        if !xcentAppGroups.isEmpty {
            let xcent: [String: Any] = [
                "com.apple.security.application-groups": xcentAppGroups
            ]
            let xcentData = try PropertyListSerialization.data(fromPropertyList: xcent, format: .xml, options: 0)
            try xcentData.write(to: appURL.appendingPathComponent("archived-expanded-entitlements.xcent"))
        }
        return appURL
    }

    // MARK: - Tests

    func testEncryptedMachOBinaryIsFlaggedAsBlockerAndNonSignable() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("preflight-enc-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }

        let encryptedBinary = try makeMachO64(cryptID: 1)
        let appURL = try makeAppBundle(in: work, machO: encryptedBinary)

        let report = try IPAPreflightService.inspectAppBundle(
            appURL,
            packageSizeBytes: 12_500_000,
            selection: nil
        )

        XCTAssertTrue(report.encryption.isEncrypted)
        XCTAssertEqual(report.encryption.cryptIDs, [1])
        XCTAssertFalse(report.isSignable)
        XCTAssertEqual(report.overallStatus, .blocker)
        XCTAssertEqual(report.architectures, ["arm64"])
        XCTAssertEqual(report.minimumOS, "16.0")
        XCTAssertEqual(report.bundleID, "org.example.audit")
        XCTAssertEqual(report.version, "2.4.1")
    }

    func testFatMachOExtractsArchitecturesAndEmbeddedAppGroups() throws {
        let arm64Slice = try makeMachO64(
            cpuType: 0x0100_000C,
            cryptID: 0,
            appGroups: ["group.org.example.shared"]
        )
        let x86Slice = try makeMachO64(cpuType: 0x0100_0007, cryptID: 0)
        let fat = makeFatMachO(slices: [
            (cpuType: 0x0100_000C, data: arm64Slice),
            (cpuType: 0x0100_0007, data: x86Slice)
        ])

        let inspected = MachOInspector.inspect(data: fat)
        XCTAssertFalse(inspected.isEncrypted)
        XCTAssertEqual(inspected.architectures, ["arm64", "x86_64"])
        XCTAssertEqual(inspected.embeddedAppGroups, ["group.org.example.shared"])
    }

    func testNestedTargetsAndAppGroupMismatchProduceActionablePreflightReport() throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("preflight-nested-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: work) }

        let plainBinary = try makeMachO64(cryptID: 0, appGroups: ["group.org.example.shared"])
        let appURL = try makeAppBundle(
            in: work,
            machO: plainBinary,
            appExtensions: ["Widget.appex"],
            watchApps: ["Companion.app"],
            xcentAppGroups: ["group.org.example.private", "group.org.example.shared"]
        )

        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let expiresAt = fixedNow.addingTimeInterval(Double((2 * 24 + 7) * 3600 + 30))
        let profilePlist: [String: Any] = [
            "Name": "Dev Wildcard",
            "TeamIdentifier": ["TEAM123456"],
            "ExpirationDate": expiresAt,
            "ProvisionedDevices": ["00008120-0011223344556677"],
            "Entitlements": [
                "application-identifier": "TEAM123456.org.example.*",
                "com.apple.security.application-groups": ["group.org.example.shared"]
            ]
        ]
        let selection = SigningProfileSelection(
            certificateNickname: "Dev Cert",
            teamID: "TEAM123456",
            certificateExpiresAt: expiresAt.addingTimeInterval(86_400),
            profilePlist: profilePlist,
            deviceUDID: "00008120-0011223344556677",
            isAppleIDCertificate: false,
            appleIDRegisteredDevices: []
        )

        let report = try IPAPreflightService.inspectAppBundle(
            appURL,
            packageSizeBytes: 4_096_000,
            selection: selection,
            now: fixedNow
        )

        XCTAssertTrue(report.isSignable)
        XCTAssertEqual(report.nestedTargets.appExtensions, ["PlugIns/Widget.appex"])
        XCTAssertEqual(report.nestedTargets.watchApps, ["Watch/Companion.app"])
        XCTAssertEqual(report.nestedTargets.appGroups, ["group.org.example.private", "group.org.example.shared"])
        XCTAssertTrue(report.certificateCompatibility.bundleIDMatches)
        XCTAssertTrue(report.certificateCompatibility.deviceUDIDIncluded)
        XCTAssertFalse(report.certificateCompatibility.isExpired)
        XCTAssertEqual(report.certificateCompatibility.expiryCountdown(now: fixedNow), "2d 7h left")
        XCTAssertEqual(report.certificateCompatibility.missingAppGroups, ["group.org.example.private"])
        XCTAssertEqual(report.suggestedOverrides, [.stripAppExtensions, .stripWatchApp, .stripAppGroups])
        XCTAssertEqual(report.overallStatus, .warning)
    }

    func testIncompatibleProfileAndExpiredCertificateAreBlockers() {
        let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)
        let expiredDate = fixedNow.addingTimeInterval(-3600)
        let profilePlist: [String: Any] = [
            "Name": "Other App Profile",
            "TeamIdentifier": ["TEAM123456"],
            "ExpirationDate": expiredDate,
            "ProvisionedDevices": ["OTHER-UDID"],
            "Entitlements": [
                "application-identifier": "TEAM123456.com.other.app"
            ]
        ]
        let selection = SigningProfileSelection(
            certificateNickname: "Old Cert",
            teamID: "TEAM123456",
            certificateExpiresAt: expiredDate,
            profilePlist: profilePlist,
            deviceUDID: "MY-UDID",
            isAppleIDCertificate: false,
            appleIDRegisteredDevices: []
        )

        let compat = IPAPreflightService.evaluateCompatibility(
            bundleID: "org.example.audit",
            requestedAppGroups: [],
            selection: selection,
            now: fixedNow
        )

        XCTAssertEqual(compat.status, .blocker)
        XCTAssertTrue(compat.isExpired)
        XCTAssertFalse(compat.bundleIDMatches)
        XCTAssertFalse(compat.deviceUDIDIncluded)
        XCTAssertEqual(compat.expiryCountdown(now: fixedNow), "Expired")
        XCTAssertEqual(compat.issues.count, 3)
    }

    func testRoutedArchiveThrowsStructuredRecoveryErrors() throws {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("routed-recovery-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: work) }

        // 1. Encrypted binary
        let encRoot = work.appendingPathComponent("enc", isDirectory: true)
        _ = try makeAppBundle(in: encRoot, machO: try makeMachO64(cryptID: 1))
        XCTAssertThrowsError(try RoutedArchive(extracted: encRoot)) { error in
            guard let recovery = error as? SigningRecoveryError,
                  case .encryptedBinaryWithDetails(let path, let bundleID, let name, let cryptIDs) = recovery else {
                return XCTFail("Expected detailed encryptedBinary error, got \(error)")
            }
            XCTAssertEqual(name, "AuditApp")
            XCTAssertEqual(bundleID, "org.example.audit")
            XCTAssertTrue(path.hasSuffix("AuditApp"))
            XCTAssertTrue(recovery.localizedDescription.contains(path))
            XCTAssertTrue(recovery.localizedDescription.contains(bundleID))
            XCTAssertEqual(cryptIDs, [1])
            XCTAssertNil(recovery.recoveryAction)
        }

        // 2. Embedded .appex
        let extRoot = work.appendingPathComponent("ext", isDirectory: true)
        _ = try makeAppBundle(in: extRoot, machO: try makeMachO64(cryptID: 0), appExtensions: ["Share.appex"])
        XCTAssertThrowsError(try RoutedArchive(extracted: extRoot)) { error in
            guard let recovery = error as? SigningRecoveryError,
                  case .unsupportedAppExtensions(let items) = recovery else {
                return XCTFail("Expected unsupportedAppExtensions error, got \(error)")
            }
            XCTAssertEqual(items, ["PlugIns/Share.appex"])
            XCTAssertEqual(recovery.recoveryAction, .stripAppExtensions)
        }

        // 3. Embedded Watch app
        let watchRoot = work.appendingPathComponent("watch", isDirectory: true)
        _ = try makeAppBundle(in: watchRoot, machO: try makeMachO64(cryptID: 0), watchApps: ["WatchApp.app"])
        XCTAssertThrowsError(try RoutedArchive(extracted: watchRoot)) { error in
            guard let recovery = error as? SigningRecoveryError,
                  case .unsupportedWatchApps(let items) = recovery else {
                return XCTFail("Expected unsupportedWatchApps error, got \(error)")
            }
            XCTAssertEqual(items, ["Watch/WatchApp.app"])
            XCTAssertEqual(recovery.recoveryAction, .stripWatchApp)
        }
    }
}
