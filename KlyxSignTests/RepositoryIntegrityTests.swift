//
//  RepositoryIntegrityTests.swift
//  KlyxSignTests
//
//  Source-tree integrity tests validating `project.yml`, bridging headers,
//  `KlyxSubstrate` target configuration, `UTType` declarations, and plist
//  entitlements/identifiers.
//

import KlyxShared
import XCTest

@MainActor
final class RepositoryIntegrityTests: XCTestCase {

    private var root: URL {
        if let override = ProcessInfo.processInfo.environment["KLYX_SRCROOT"] {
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
        let host = try read("KlyxSign/App/KlyxSignApp.swift")
        XCTAssertTrue(host.contains("@main"), "KlyxSignApp.swift must be the @main entry point")

        let walker = FileManager.default.enumerator(
            at: root.appendingPathComponent("KlyxSign"),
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
        XCTAssertEqual(mainFiles, ["KlyxSignApp.swift"])
    }

    func testBrandSourceIsNotBundledAsResources() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("Resources/Brand/**"))
        XCTAssertTrue(yml.contains("KlyxSign/Resources/Assets.xcassets"))
    }

    // MARK: - Bridging header & search paths

    func testBridgingHeaderIncludesResolve() throws {
        let header = try read("KlyxSign/Shared/KlyxSign-Bridging-Header.h")
        let searchPaths = [
            "Core/KlyxDeviceLink",
            "Core/KlyxMachO",
            "Core/KlyxGuestRuntime",
            "KlyxSign/Services",
            "KlyxSign/Shared"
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
        XCTAssertTrue(exists("Config/KlyxSign.entitlements"))
        XCTAssertTrue(exists("KlyxSign/Shared/KlyxSign-Bridging-Header.h"))
    }

    func testKlyxSubstrateExportsMSHookABI() throws {
        let hookHeader = try read("Core/KlyxHook/KlyxHook.h")
        for sym in ["MSHookFunction", "MSHookMessageEx", "MSGetImageByName", "MSFindSymbol"] {
            XCTAssertTrue(hookHeader.contains(sym), "Core/KlyxHook/KlyxHook.h must export \(sym)")
        }
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("Core/KlyxHook"))
        XCTAssertTrue(yml.contains("@rpath/KlyxSubstrate.framework/KlyxSubstrate"))
    }

    func testCompatDefinesAllCustomUTTypes() throws {
        let compat = try read("KlyxSign/App/Compat.swift")
        for ext in ["ipa", "tipa", "p12", "mobileprovision", "deb", "dylib", "klyxAppBackup"] {
            XCTAssertTrue(compat.contains("var \(ext): UTType"), "Compat.swift must declare UTType.\(ext)")
        }
    }

    // MARK: - Configuration correctness

    func testBackgroundTaskIdentifierMatchesCode() throws {
        let plist = try read("Config/Info.plist")
        let renewal = try read("KlyxSign/Services/BackgroundRenewalService.swift")
        XCTAssertTrue(plist.contains("com.klyxsign.renewal"))
        XCTAssertTrue(renewal.contains("Klyx.renewalTaskID"))
        let klyxEnv = try read("Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift")
        XCTAssertTrue(klyxEnv.contains("\"com.klyxsign.renewal\""))
    }

    func testURLSchemeMatchesInfoPlist() throws {
        let plist = try read("Config/Info.plist")
        XCTAssertTrue(plist.contains("<string>klyxsign</string>"))
        let klyxEnv = try read("Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift")
        XCTAssertTrue(klyxEnv.contains("urlScheme = \"klyxsign\""))
    }

    func testAppGroupIsConsistent() throws {
        let entitlements = try read("Config/KlyxSign.entitlements")
        let env = try read("Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift")
        let sync = try read("KlyxSign/Services/CertificateSyncService.swift")
        XCTAssertTrue(entitlements.contains("group.com.klyxsign.app"))
        XCTAssertTrue(env.contains("\"group.com.klyxsign.app\""))
        XCTAssertTrue(sync.contains("Klyx.appGroupID"))
    }

    func testBonjourServiceMatchesListener() throws {
        let plist = try read("Config/Info.plist")
        let transfer = try read("KlyxSign/Services/LocalTransferService.swift")
        XCTAssertTrue(plist.contains("_http._tcp"))
        XCTAssertTrue(transfer.contains("\"_http._tcp\""))
    }
}
