//
//  RepositoryIntegrityTests.swift
//  VexSignTests
//
//  Source-tree integrity tests validating `project.yml`, bridging headers,
//  `VexSubstrate` target configuration, `UTType` declarations, and plist
//  entitlements/identifiers.
//

import VexShared
import XCTest

@MainActor
final class RepositoryIntegrityTests: XCTestCase {

    private var root: URL {
        if let override = ProcessInfo.processInfo.environment["VEX_SRCROOT"] {
            return URL(fileURLWithPath: override)
        }
        var dir = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 {
            dir.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: dir.appendingPathComponent("project.yml").path) {
                return dir
            }
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    }

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(relative).path)
    }

    // MARK: - Single entry point & Brand hygiene

    func testHostDeclaresExactlyOneMain() throws {
        let host = try read("VexSign/App/VexSignApp.swift")
        XCTAssertTrue(host.contains("@main"), "VexSignApp.swift must be the @main entry point")

        let walker = FileManager.default.enumerator(
            at: root.appendingPathComponent("VexSign"),
            includingPropertiesForKeys: nil
        )
        var mainFiles: [String] = []
        while let url = walker?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            let src = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            if src.contains("\n@main") || src.hasPrefix("@main") {
                mainFiles.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(mainFiles, ["VexSignApp.swift"])
    }

    func testBrandSourceIsNotBundledAsResources() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("Resources/Brand/**"))
        XCTAssertTrue(yml.contains("VexSign/Resources/Assets.xcassets"))
    }

    // MARK: - Bridging header & search paths

    func testBridgingHeaderIncludesResolve() throws {
        let header = try read("VexSign/Shared/VexSign-Bridging-Header.h")
        let searchPaths = [
            "Core/VexDeviceLink",
            "Core/VexMachO",
            "Core/VexGuestRuntime",
            "VexSign/Services",
            "VexSign/Shared"
        ]

        let pattern = "#(?:include|import)\\s+\"([^\"]+)\""
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(header.startIndex..., in: header)
        let referenced = regex.matches(in: header, range: range).compactMap { match -> String? in
            guard let capture = Range(match.range(at: 1), in: header) else { return nil }
            return String(header[capture])
        }

        XCTAssertFalse(referenced.isEmpty)
        for name in referenced where !name.hasPrefix("../") {
            let found = searchPaths.contains { exists("\($0)/\(name)") }
            XCTAssertTrue(found, "Bridging header includes \"\(name)\" but no HEADER_SEARCH_PATH contains it")
        }
    }

    func testHeaderSearchPathsExist() throws {
        let yml = try read("project.yml")
        let pattern = "\\$\\(SRCROOT\\)/([A-Za-z0-9_/.-]+)"
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(yml.startIndex..., in: yml)
        let paths = Set(regex.matches(in: yml, range: range).compactMap { match -> String? in
            guard let capture = Range(match.range(at: 1), in: yml) else { return nil }
            return String(yml[capture])
        })
        XCTAssertFalse(paths.isEmpty)
        for path in paths {
            XCTAssertTrue(exists(path), "project.yml references $(SRCROOT)/\(path) which does not exist")
        }
    }

    func testInfoPlistAndEntitlementsReferenced() {
        XCTAssertTrue(exists("Config/Info.plist"))
        XCTAssertTrue(exists("Config/VexSign.entitlements"))
        XCTAssertTrue(exists("VexSign/Shared/VexSign-Bridging-Header.h"))
    }

    func testVexSubstrateExportsMSHookABI() throws {
        let hookHeader = try read("Core/VexHook/VexHook.h")
        for sym in ["MSHookFunction", "MSHookMessageEx", "MSGetImageByName", "MSFindSymbol"] {
            XCTAssertTrue(hookHeader.contains(sym), "Core/VexHook/VexHook.h must export \(sym)")
        }
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("Core/VexHook"))
        XCTAssertTrue(yml.contains("@rpath/VexSubstrate.framework/VexSubstrate"))
    }

    func testCompatDefinesAllCustomUTTypes() throws {
        let compat = try read("VexSign/App/Compat.swift")
        for ext in ["ipa", "tipa", "p12", "mobileprovision", "deb", "dylib", "vexAppBackup"] {
            XCTAssertTrue(compat.contains("var \(ext): UTType"), "Compat.swift must declare UTType.\(ext)")
        }
    }

    // MARK: - Configuration correctness

    func testBackgroundTaskIdentifierMatchesCode() throws {
        let plist = try read("Config/Info.plist")
        let renewal = try read("VexSign/Services/BackgroundRenewalService.swift")
        XCTAssertTrue(plist.contains("com.vexsign.renewal"))
        XCTAssertTrue(renewal.contains("Vex.renewalTaskID"))
        let vexEnv = try read("Packages/VexShared/Sources/VexShared/VexEnvironment.swift")
        XCTAssertTrue(vexEnv.contains("\"com.vexsign.renewal\""))
    }

    func testURLSchemeMatchesInfoPlist() throws {
        let plist = try read("Config/Info.plist")
        XCTAssertTrue(plist.contains("<string>vexsign</string>"))
        let vexEnv = try read("Packages/VexShared/Sources/VexShared/VexEnvironment.swift")
        XCTAssertTrue(vexEnv.contains("urlScheme = \"vexsign\""))
    }

    func testAppGroupIsConsistent() throws {
        let entitlements = try read("Config/VexSign.entitlements")
        let env = try read("Packages/VexShared/Sources/VexShared/VexEnvironment.swift")
        let sync = try read("VexSign/Services/CertificateSyncService.swift")
        XCTAssertTrue(entitlements.contains("group.com.vexsign.app"))
        XCTAssertTrue(env.contains("\"group.com.vexsign.app\""))
        XCTAssertTrue(sync.contains("Vex.appGroupID"))
    }

    func testBonjourServiceMatchesListener() throws {
        let plist = try read("Config/Info.plist")
        let transfer = try read("VexSign/Services/LocalTransferService.swift")
        XCTAssertTrue(plist.contains("_http._tcp"))
        XCTAssertTrue(transfer.contains("\"_http._tcp\""))
    }
}
