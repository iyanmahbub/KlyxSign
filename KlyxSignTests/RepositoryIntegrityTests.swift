//
//  RepositoryIntegrityTests.swift
//  KlyxSignTests
//
//  These tests encode the assumptions that project.yml depends on. They run against the
//  source tree (not the built app), because every exclusion/rename in the project file is
//  a claim about the vendored code that can silently become false after a re-vendor.
//
//  Point KLYX_SRCROOT at the checkout, or they fall back to the test bundle's ancestors.
//

import KlyxShared
import XCTest

@MainActor
final class RepositoryIntegrityTests: XCTestCase {

    // MARK: - Locating the checkout

    private var root: URL {
        if let override = ProcessInfo.processInfo.environment["KLYX_SRCROOT"] {
            return URL(fileURLWithPath: override)
        }
        // Walk up from this file until project.yml appears.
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

    // MARK: - Single entry point

    func testHostDeclaresExactlyOneMain() throws {
        let host = try read("KlyxSign/App/KlyxSignApp.swift")
        XCTAssertTrue(host.contains("@main"), "KlyxSignApp.swift must be the @main entry point")
    }

    func testProjectExcludesCompetingEntryPoints() throws {
        let yml = try read("project.yml")
        // Each of these declares @main or a main() and would break the single-entry rule.
        let mustExclude = [
            "LiveContainerSwiftUI/App/LiveContainerSwiftUIApp.swift",
            "LaunchAppExtension/**",
            "LiveContainer/main.c",
            "litehook/Tests/**",
            "SayoSignApp.swift",
            "main.swift"
        ]
        for path in mustExclude {
            XCTAssertTrue(yml.contains(path), "project.yml must exclude \(path)")
        }
    }

    func testBrandSourceIsNotBundledAsResources() throws {
        let yml = try read("project.yml")
        // `KlyxSign/Resources/Brand/` owns the artwork; the asset catalog carries the
        // derivatives the app actually loads. Nothing excludes Brand/ implicitly:
        // XcodeGen has no .gitignore integration, and it guesses the build phase from
        // the extension, so an un-excluded PNG under a source path is copied into the
        // bundle. The failure is silent — a 2.9 MB master and an archived icon ship
        // and nobody notices until someone audits the .app.
        XCTAssertTrue(yml.contains("Resources/Brand/**"),
                      "the app target must exclude Resources/Brand/** so the master "
                      + "and the archived icon are not copied into the bundle")
        XCTAssertTrue(yml.contains("KlyxSign/Resources/Assets.xcassets"),
                      "the catalog must stay a source, since it is what Brand/ is "
                      + "staged into")
    }

    func testExcludedExtensionTargetsStillExist() {
        // If a re-vendor renames these, the excludes silently stop matching and Xcode
        // starts compiling app extensions into the host.
        XCTAssertTrue(exists("Engines/KlyxSandbox/LiveProcess"))
        XCTAssertTrue(exists("Engines/KlyxSandbox/ShareExtension"))
        XCTAssertTrue(exists("Engines/KlyxSandbox/TestJITLess"))
        XCTAssertTrue(exists("Engines/KlyxSandbox/TweakLoader"))
    }

    // MARK: - ZSign / OpenSSL substitution

    func testZSignRequiresOpenSSLSoMustStayExcluded() throws {
        // Documents *why* ZSign is excluded: it includes OpenSSL headers that are not vendored.
        let opensslSource = try read("Engines/KlyxSandbox/ZSign/openssl.cpp")
        XCTAssertTrue(opensslSource.contains("openssl/cms.h") || opensslSource.contains("openssl/pem.h"),
                      "ZSign still needs OpenSSL; the ZSigner shim must remain the signing path")
        XCTAssertFalse(exists("Engines/KlyxSandbox/Dependencies/OpenSSL.xcframework"),
                       "If OpenSSL gets vendored, ZSign could be re-enabled instead of the shim")
    }

    func testShimImplementsEveryZSignerSelectorLCUtilsCalls() throws {
        let lcUtils = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
        let shim = try read("KlyxSign/Services/KlyxSignerShim.m")

        // Every ZSigner selector invoked in LCUtils.m must appear in the shim.
        // Call sites use both `[ZSigner ...]` and `[NSClassFromString(@"ZSigner") ...]`.
        let pattern = "\\[(?:NSClassFromString\\(@\"ZSigner\"\\)|ZSigner)\\s+([a-zA-Z]+)"
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(lcUtils.startIndex..., in: lcUtils)
        let selectors = Set(regex.matches(in: lcUtils, range: range).compactMap { match -> String? in
            guard let capture = Range(match.range(at: 1), in: lcUtils) else { return nil }
            return String(lcUtils[capture])
        })

        XCTAssertFalse(selectors.isEmpty, "Expected ZSigner call sites in LCUtils.m")
        for selector in selectors {
            XCTAssertTrue(shim.contains(selector), "KlyxSignerShim.m is missing +\(selector)")
        }
    }

    // MARK: - Bridging header paths

    func testBridgingHeaderIncludesResolve() throws {
        let header = try read("KlyxSign/Shared/KlyxSign-Bridging-Header.h")

        // Every quoted #include/#import of an Engines file must exist relative to one of
        // the HEADER_SEARCH_PATHS in project.yml.
        let searchPaths = [
            "Engines/KlyxCoreC/include",
            "Engines/KlyxSandbox",
            "Engines/KlyxSandbox/LiveContainer",
            "Engines/KlyxSandbox/LiveContainerSwiftUI",
            "Engines/KlyxSignerUI/Sources"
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

    // MARK: - Merged-module collision guards

    func testDockAppIconViewWasRenamed() throws {
        let dock = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift")
        // KlyxSignerUI/Theme.swift declares `struct AppIconView`; the dock must not.
        XCTAssertFalse(dock.contains("struct AppIconView"),
                       "Run Tools/klyx-prepare.sh: the dock's AppIconView collides with Theme.swift's")
        XCTAssertTrue(dock.contains("struct LCDockAppIconView"))
    }

    func testSwiftHeaderImportWasRenamed() throws {
        let lcUtils = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
        XCTAssertTrue(lcUtils.contains("\"KlyxSign-Swift.h\""),
                      "Run Tools/klyx-prepare.sh: ObjC must import the generated header by our module name")
        XCTAssertFalse(lcUtils.contains("\"LiveContainerSwiftUI-Swift.h\""))
    }

    func testOnlyOneUTTypeExtensionContributesMembers() throws {
        // SayoSignApp.swift (excluded) and Shared.swift (included) both extend UTType with
        // `ipa`/`tipa`/`p12`/`deb`/`dylib`. If SayoSignApp.swift were ever re-included,
        // those members would be declared twice.
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("SayoSignApp.swift"))
        let shared = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/Shared.swift")
        XCTAssertTrue(shared.contains("extension UTType"))
        XCTAssertTrue(shared.contains("static let ipa"))
    }

    // MARK: - NSUserDefaults category names as Swift imports them

    /// `UserDefaults.lcShared()` in the vendored Swift resolves through
    /// `+ (instancetype)lcSharedDefaults`: the Objective-C importer elides the
    /// class-name suffix ("Defaults"), so that method is imported as `lcShared()`.
    /// A separate `+lcShared` alias is NOT a fix -- it produces a second
    /// `lcShared()` candidate and every call site fails with "ambiguous use of
    /// 'lcShared()'". The alias must stay out of the vendored headers.
    func testLCSharedAliasStaysOut() throws {
        let header = try read("Engines/KlyxSandbox/LiveContainer/utils.h")
        XCTAssertTrue(header.contains("+ (instancetype)lcSharedDefaults;"),
                      "utils.h must declare +lcSharedDefaults: it imports as lcShared()")
        XCTAssertFalse(header.contains("+ (instancetype)lcShared;"),
                       "Run Tools/klyx-prepare.sh: the +lcShared alias must be removed")

        let impl = try read("Engines/KlyxSandbox/LiveContainer/LCBootstrap.m")
        XCTAssertFalse(impl.contains("+ (instancetype)lcShared {"),
                       "Run Tools/klyx-prepare.sh: LCBootstrap.m must not implement +lcShared")
    }

    /// Every other lc* category member the compiled Swift calls must already be declared
    /// upstream. This guards the general case behind the lcShared bug.
    func testSwiftyCalledDefaultsMembersAreDeclared() throws {
        let header = try read("Engines/KlyxSandbox/LiveContainer/utils.h")
        // Only the members the *host* target compiles are relevant.
        let compiledSwift = [
            "Engines/KlyxSandbox/LiveContainerSwiftUI/Views/AppList/LCAppListView.swift",
            "Engines/KlyxSandbox/LiveContainerSwiftUI/Views/LCTabView.swift",
            "Engines/KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift"
        ]

        let pattern = "UserDefaults\\.(lc[A-Za-z]+)\\("
        let regex = try NSRegularExpression(pattern: pattern)
        var called = Set<String>()
        for path in compiledSwift {
            let text = try read(path)
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                if let capture = Range(match.range(at: 1), in: text) {
                    called.insert(String(text[capture]))
                }
            }
        }

        XCTAssertFalse(called.isEmpty, "Expected UserDefaults.lc* calls in the compiled views")
        for member in called {
            // The ObjC importer elides a suffix matching the type name, so
            // `+lcSharedDefaults` imports as `lcShared()`; accept both spellings.
            let spellings = [member, member + "Defaults"]
            XCTAssertTrue(spellings.contains { header.contains(")\($0);") || header.contains(")\($0) ") },
                          "UserDefaults.\(member)() is called but not declared in utils.h")
        }
    }

    // MARK: - Bundle resource hygiene

    /// LiveContainer/Info.plist is a target plist. If it is ever copied as a resource it lands
    /// at the bundle root and overwrites Config/Info.plist, silently discarding the URL scheme,
    /// background modes and document types.
    func testSandboxInfoPlistIsExcludedAsResource() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("\"LiveContainer/Info.plist\""),
                      "project.yml must exclude LiveContainer/Info.plist or it overwrites the app's")
    }

    /// Resources are owned by exactly one folder reference; the parent group must not sweep
    /// them in as well, which would add every asset and .lproj twice.
    func testResourcesAreOwnedOnce() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("\"Resources/**\""),
                      "The Engines/KlyxSandbox group must exclude Resources/** to avoid duplicates")
        // Exactly one buildPhase: resources entry for KlyxSandbox/Resources.
        let occurrences = yml.components(separatedBy: "path: Engines/KlyxSandbox/Resources").count - 1
        XCTAssertEqual(occurrences, 1, "Engines/KlyxSandbox/Resources must be declared once")
    }

    // MARK: - Undefined symbols

    func testDyldGetSdkVersionIsDefinedByCompat() throws {
        // Called from LCAppInfo.m and OfflineClassicModeProbe.m; not defined in Engines/.
        let compat = try read("KlyxSign/App/Compat.m")
        XCTAssertTrue(compat.contains("uint32_t dyld_get_sdk_version("),
                      "Compat.m must define dyld_get_sdk_version or the app fails to link")
    }

    // MARK: - Configuration correctness

    func testBackgroundTaskIdentifierMatchesCode() throws {
        let plist = try read("Config/Info.plist")
        let renewal = try read("KlyxSign/Services/BackgroundRenewalService.swift")
        XCTAssertTrue(plist.contains("com.klyxsign.renewal"),
                      "BGTaskSchedulerPermittedIdentifiers must list the identifier the code registers")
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
        // The plist advertises _http._tcp; LocalTransferService must publish that type.
        let plist = try read("Config/Info.plist")
        let transfer = try read("KlyxSign/Services/LocalTransferService.swift")
        XCTAssertTrue(plist.contains("_http._tcp"))
        XCTAssertTrue(transfer.contains("\"_http._tcp\""))
    }

}
