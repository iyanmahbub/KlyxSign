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

import XCTest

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
            "main.swift",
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
            guard let r = Range(match.range(at: 1), in: lcUtils) else { return nil }
            return String(lcUtils[r])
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
            "Engines/KlyxSignerUI/Sources",
        ]

        let pattern = "#(?:include|import)\\s+\"([^\"]+)\""
        let regex = try NSRegularExpression(pattern: pattern)
        let range = NSRange(header.startIndex..., in: header)
        let referenced = regex.matches(in: header, range: range).compactMap { match -> String? in
            guard let r = Range(match.range(at: 1), in: header) else { return nil }
            return String(header[r])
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
            guard let r = Range(match.range(at: 1), in: yml) else { return nil }
            return String(yml[r])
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

    // MARK: - Undeclared NSUserDefaults category method

    /// `UserDefaults.lcShared()` is called from compiled vendored Swift but declared nowhere
    /// upstream. Tools/klyx-prepare.sh adds the declaration and implementation as an alias of
    /// +lcSharedDefaults. If that patch is missing, the Swift side fails to compile with
    /// "type 'UserDefaults' has no member 'lcShared'" — and the error points at vendored code,
    /// which makes it confusing to diagnose.
    func testLCSharedIsDeclaredAndImplemented() throws {
        let header = try read("Engines/KlyxSandbox/LiveContainer/utils.h")
        XCTAssertTrue(header.contains("+ (instancetype)lcShared;"),
                      "Run Tools/klyx-prepare.sh: utils.h must declare +lcShared")

        let impl = try read("Engines/KlyxSandbox/LiveContainer/LCBootstrap.m")
        XCTAssertTrue(impl.contains("+ (instancetype)lcShared {"),
                      "Run Tools/klyx-prepare.sh: LCBootstrap.m must implement +lcShared")

        // The patch must not have been injected into the middle of lcSharedDefaults.
        XCTAssertFalse(impl.contains("+ (instancetype)lcSharedDefaults {\n+ (instancetype)lcShared {"),
                       "The lcShared alias landed inside lcSharedDefaults' body")
        // And it must delegate, not duplicate storage logic.
        XCTAssertTrue(impl.contains("return [self lcSharedDefaults];"))
    }

    /// Every other lc* category member the compiled Swift calls must already be declared
    /// upstream. This guards the general case behind the lcShared bug.
    func testSwiftyCalledDefaultsMembersAreDeclared() throws {
        let header = try read("Engines/KlyxSandbox/LiveContainer/utils.h")
        // Only the members the *host* target compiles are relevant.
        let compiledSwift = [
            "Engines/KlyxSandbox/LiveContainerSwiftUI/Views/AppList/LCAppListView.swift",
            "Engines/KlyxSandbox/LiveContainerSwiftUI/Views/LCTabView.swift",
            "Engines/KlyxSandbox/LiveContainerSwiftUI/MultitaskSupport/MultitaskDockView.swift",
        ]

        let pattern = "UserDefaults\\.(lc[A-Za-z]+)\\("
        let regex = try NSRegularExpression(pattern: pattern)
        var called = Set<String>()
        for path in compiledSwift {
            let text = try read(path)
            let range = NSRange(text.startIndex..., in: text)
            for match in regex.matches(in: text, range: range) {
                if let r = Range(match.range(at: 1), in: text) {
                    called.insert(String(text[r]))
                }
            }
        }

        XCTAssertFalse(called.isEmpty, "Expected UserDefaults.lc* calls in the compiled views")
        for member in called {
            XCTAssertTrue(header.contains(")\(member);") || header.contains(")\(member) "),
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
        let klyxEnv = try read("KlyxSign/Shared/KlyxEnvironment.swift")
        XCTAssertTrue(klyxEnv.contains("\"com.klyxsign.renewal\""))
    }

    func testURLSchemeMatchesInfoPlist() throws {
        let plist = try read("Config/Info.plist")
        XCTAssertTrue(plist.contains("<string>klyxsign</string>"))
        let klyxEnv = try read("KlyxSign/Shared/KlyxEnvironment.swift")
        XCTAssertTrue(klyxEnv.contains("urlScheme = \"klyxsign\""))
    }

    func testAppGroupIsConsistent() throws {
        let entitlements = try read("Config/KlyxSign.entitlements")
        let env = try read("KlyxSign/Shared/KlyxEnvironment.swift")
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


    // MARK: - Identity invariants
    //
    // The app builds on two upstream projects. These tests pin the line
    // between what may be renamed (what a user sees) and what may not (attribution
    // and things compiled code looks up by name). They also pin the fixes that were
    // needed to make the rename coherent, so a re-vendor cannot quietly undo them.

    func testAttributionIsPreserved() throws {
        // Renaming an app does not remove the licence obligations of its sources.
        let settings = try read("Engines/KlyxSignerUI/Sources/SettingsView.swift")
        XCTAssertTrue(settings.contains("https://github.com/murk-sus/SayoSign"),
                      "The upstream project link must stay reachable: GPL-3.0 attribution.")
        for engine in ["KlyxSandbox", "KlyxSignerUI", "KlyxCoreC", "KlyxHook", "KlyxIdev"] {
            XCTAssertTrue(exists("Engines/\(engine)/LICENSE"),
                          "Engines/\(engine)/LICENSE is required for redistribution")
        }
        XCTAssertTrue(exists("NOTICE"))
    }

    func testVendoredCopyrightHeadersIntact() throws {
        // Spot-check one file per engine tree for the upstream notice.
        for file in ["Engines/KlyxSandbox/ZSign/zsigner.cpp",
                     "Engines/KlyxSandbox/litehook/src/litehook.c"] {
            guard exists(file) else { continue }
            XCTAssertTrue(try read(file).lowercased().contains("copyright"),
                          "\(file) lost its upstream copyright header")
        }
    }

    func testNoBrandLeaksInCompiledSignerStrings() throws {
        // User-visible strings must say KlyxSign. URLs are exempt: they are the
        // attribution. SayoSignApp.swift and main.swift are excluded from the
        // target, so they are allowed to keep their own name.
        let skipped: Set<String> = ["SayoSignApp.swift", "main.swift"]
        for file in fileList("Engines/KlyxSignerUI/Sources", suffix: ".swift") where !skipped.contains(file) {
            let source = try read("\(file)")
            for match in stringLiterals(in: source) where match.contains("SayoSign")
                && !match.contains("://") && !match.contains("github.io") {
                XCTFail("\(file) still shows the old brand: \(match)")
            }
        }
    }

    func testUDIDRoundTripUsesTheRegisteredScheme() throws {
        // Installer posts klyxsign://udid; AppState must accept that scheme, and
        // Config/Info.plist must register it. All three have to agree.
        let installer = try read("Engines/KlyxSignerUI/Sources/Installer.swift")
        let appState = try read("Engines/KlyxSignerUI/Sources/AppState.swift")
        let plist = try read("Config/Info.plist")
        XCTAssertTrue(installer.contains("klyxsign://udid"))
        XCTAssertTrue(appState.contains("url.scheme == \"klyxsign\""))
        XCTAssertTrue(plist.contains("<string>klyxsign</string>"))
        XCTAssertFalse(installer.contains("sayosign://"), "the old scheme is not registered")
    }

    func testContainerPathsAreNotDoubled() throws {
        // Paths.support already ends in KlyxSign; a brand pass over
        // "SayoSign/container-launch.plist" would otherwise yield KlyxSign/KlyxSign.
        let container = try read("Engines/KlyxSignerUI/Sources/Container.swift")
        XCTAssertFalse(container.contains("\"KlyxSign/"), "paths are already relative to Paths.support")
        XCTAssertTrue(container.contains("\"container-launch.plist\""))
    }

    func testKeychainServiceMigrates() throws {
        // The service name seeds from the old brand. Renaming it without a
        // fallback would lose the stored .p12 password on an existing install.
        let services = try read("Engines/KlyxSignerUI/Sources/Services.swift")
        XCTAssertTrue(services.contains("static let service = \"com.klyxsign.app\""))
        XCTAssertTrue(services.contains("legacyService"))
    }

    func testAppUrlSchemeMatchesBundleId() throws {
        // +[LCUtils appUrlScheme] must not assume CFBundleURLTypes[0] is ours.
        let lcUtils = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
        XCTAssertTrue(lcUtils.contains("CFBundleURLName"),
                      "appUrlScheme should match on the bundle id, not the index")
    }

    func testMergedLocalisationsCarryBothStrings() throws {
        // Tools/klyx-presentation.py merges NSLocalNetworkUsageDescription into the
        // sandbox InfoPlist.strings for the eight shared languages, and
        // project.yml excludes the signer copy. Both sides must stay in sync.
        let yml = try read("project.yml")
        for lang in ["ar", "de", "es", "fr", "it", "ja", "ru", "tr"] {
            XCTAssertTrue(yml.contains("\"\(lang).lproj/**\""),
                          "project.yml must exclude \(lang).lproj to avoid a duplicate output")
        }
    }

    func testSingleAssetCatalogOwnsAppIconAndAccent() throws {
        // Two catalogs both defining AppIcon would collide in actool; the app
        // compiles exactly one, staged by Tools/stage-assets.py.
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("KlyxSign/Resources/Assets.xcassets"))
        XCTAssertTrue(yml.contains("\"Assets.xcassets/**\""), "upstream catalogs must be excluded")
        XCTAssertTrue(exists("KlyxSign/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"))
        XCTAssertTrue(exists("KlyxSign/Resources/Brand/Brandmark.png"),
                      "the plated brandmark, used where no mask is applied")
        XCTAssertTrue(exists("KlyxSign/Resources/Brand/AppIcon1024.png"),
                      "brand art is source and must not live only in the generated catalog")
        XCTAssertTrue(yml.contains("ASSETCATALOG_COMPILER_APPICON_NAME: \"AppIcon\""))
    }

    func testNoFolderReferenceCarriesExcludes() throws {
        // XcodeGen computes excludes for a `type: folder` source and then ignores
        // them (SourceGenerator.swift, .folder branch), so an excluded binary
        // ships anyway. Every resource that needs an exclude must be a group.
        let yml = try read("project.yml")
        var current: [String] = []
        var inFolder = false
        for line in yml.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            if text.contains("- path:") { current = [text]; inFolder = false }
            if text.contains("type: folder") { inFolder = true }
            if text.contains("excludes:") && inFolder {
                XCTFail("A folder reference cannot exclude files: \(current)")
            }
        }
    }

    func testCertificateStorageKeysMatchSandbox() throws {
        // CertificateSyncService writes the keys the vendored LCUtils.m reads.
        let lcUtils = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
        let sync = try read("KlyxSign/Services/CertificateSyncService.swift")
        for key in ["LCCertificateData", "LCCertificatePassword"] {
            XCTAssertTrue(lcUtils.contains(key), "Sandbox no longer reads \(key)")
            XCTAssertTrue(sync.contains(key), "CertificateSyncService must write \(key)")
        }
    }

    // MARK: - Architectural boundary (hexagonal)

    /// Mirrors Tools/klyx-arch-check.py. The Python script runs in CI on Linux too; these
    /// cases make the same failure visible in Xcode, next to the code it protects.
    private static let strictLayers = ["KlyxSign/Features", "KlyxSign/DesignSystem"]

    private static let allowedImports: Set<String> = [
        "SwiftUI", "Foundation", "Combine", "CoreGraphics", "Charts",
        "UniformTypeIdentifiers", "AppIntents", "AppIntentsUI", "WidgetKit",
        "CoreTransferable", "Observation", "PhotosUI",
    ]

    private static let forbiddenSymbols = [
        // vendored signer
        "AppState", "CertificateImportCoordinator", "SayoCore", "KlyxSignerShim",
        "RepoSource", "StoredCertificate",
        // vendored sandbox
        "DataManager", "SharedModel", "LCAppInfo", "LCAppModel", "LCAppListView",
        "LCUtils", "LCSharedUtils", "LCPath", "LCAppSortManager", "MultitaskManager",
        "DownloadHelper", "SceneDelegate",
        // vendored views that ScreenFactory alone may name
        "SourcesView", "LibraryView", "CertificatesView", "SettingsView",
        // host internals reachable only through a port
        "BackgroundRenewalService", "CertificateSyncService", "LocalTransferService",
        "SmartInstallRouter", "EncryptedVaultService", "ScreenFactory",
        // engine-owned design tokens
        "SayoType", "BrandMark",
    ]

    private static let forbiddenSystemAPIs = [
        "FileManager", "UserDefaults", "Keychain", "SecItem", "UIApplication",
        "URLSession", "CryptoKit",
    ]

    private func strictLayerFiles() -> [String] {
        var out: [String] = []
        for directory in Self.strictLayers {
            let base = root.appendingPathComponent(directory)
            let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
            while let url = walker?.nextObject() as? URL where url.pathExtension == "swift" {
                out.append(url.path.replacingOccurrences(of: root.path + "/", with: ""))
            }
        }
        return out.sorted()
    }

    /// Drops // and /* */ comments so a doc comment mentioning `AppState` does not fail
    /// the build while a real reference would.
    private func withoutComments(_ source: String) -> String {
        var out = ""
        var index = source.startIndex
        var inString = false
        while index < source.endIndex {
            let character = source[index]
            if inString {
                out.append(character)
                if character == "\\" {
                    let next = source.index(after: index)
                    if next < source.endIndex { out.append(source[next]); index = next }
                } else if character == "\"" {
                    inString = false
                }
                index = source.index(after: index)
                continue
            }
            if character == "\"" { inString = true; out.append(character); index = source.index(after: index); continue }
            if source[index...].hasPrefix("//") {
                while index < source.endIndex && source[index] != "\n" { index = source.index(after: index) }
                continue
            }
            if source[index...].hasPrefix("/*") {
                if let end = source.range(of: "*/", range: index..<source.endIndex) {
                    index = end.upperBound
                } else {
                    index = source.endIndex
                }
                continue
            }
            out.append(character)
            index = source.index(after: index)
        }
        return out
    }

    func testFeatureLayersImportOnlyGenericModules() throws {
        for file in strictLayerFiles() {
            let source = withoutComments(try read(file))
            for line in source.split(separator: "\n") {
                let text = line.trimmingCharacters(in: .whitespaces)
                guard text.hasPrefix("import ") else { continue }
                let module = text.dropFirst("import ".count).trimmingCharacters(in: .whitespaces)
                XCTAssertTrue(Self.allowedImports.contains(module),
                              "\(file) imports \(module); Features/ and DesignSystem/ may import only generic SDK modules")
            }
        }
    }

    func testFeatureLayersNeverNameAnEngineSymbol() throws {
        for file in strictLayerFiles() {
            let source = withoutComments(try read(file))
            for symbol in Self.forbiddenSymbols + Self.forbiddenSystemAPIs {
                if let range = source.range(of: symbol) {
                    let line = source[source.startIndex..<range.lowerBound].filter { $0 == "\n" }.count + 1
                    XCTFail("\(file):\(line) names \(symbol); it must go through a port in Shared/Ports.swift")
                }
            }
        }
    }

    func testEveryPortHasExactlyOneImplementation() throws {
        let ports = try read("KlyxSign/Shared/Ports.swift")
        let declared = stringLiterals(in: "")
            + ports.components(separatedBy: "protocol ")
                .dropFirst()
                .map { $0.prefix { $0.isLetter || $0.isNumber || $0 == "_" } }
                .map(String.init)
                .filter { !$0.isEmpty }
        XCTAssertGreaterThanOrEqual(declared.count, 8, "Shared/Ports.swift should declare the full port set")

        let hostFiles = fileListRecursive("KlyxSign").filter {
            !$0.hasPrefix("KlyxSign/Features") && !$0.hasPrefix("KlyxSign/Shared")
        }
        for port in declared {
            let implementers = hostFiles.filter { file in
                let source = (try? withoutComments(read(file))) ?? ""
                // A declaration, not a usage: `struct X: Port` / `final class X: A, Port`.
                return source.range(of: "\\b(struct|final class|class|enum|actor)\\s+\\w+[^\\{\\n]*[:][^\\{\\n]*\\b\(port)\\b",
                                    options: .regularExpression) != nil
            }
            XCTAssertEqual(implementers.count, 1,
                           "\(port) must have exactly one implementation outside Features/; found \(implementers)")
        }
    }

    func testDependencyContainerWiresEveryPort() throws {
        let ports = try read("KlyxSign/Shared/Ports.swift")
        let container = try read("KlyxSign/App/DependencyContainer.swift")
        for piece in ports.components(separatedBy: "protocol ").dropFirst() {
            let name = String(piece.prefix { $0.isLetter || $0.isNumber || $0 == "_" })
            guard !name.isEmpty else { continue }
            XCTAssertTrue(container.contains(name), "DependencyContainer does not wire \(name)")
        }
    }

    // MARK: - Live Activity target

    func testLiveActivityTargetIsRegistered() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("KlyxSignLiveActivity:"), "the extension target must be declared")
        XCTAssertTrue(yml.contains("PRODUCT_BUNDLE_IDENTIFIER: com.klyxsign.app.liveactivity"),
                      "the extension bundle id must be com.klyxsign.app.liveactivity")
        XCTAssertTrue(yml.contains("com.apple.widgetkit-extension") || exists("Platform/Info.plist"),
                      "the extension must declare the widgetkit extension point")
        XCTAssertTrue(yml.contains("- target: KlyxSignLiveActivity"),
                      "the app must embed the extension; without it no Live Activity can start")
    }

    func testLiveActivityExtensionPointIsWidgetKit() throws {
        let plist = try read("Platform/Info.plist")
        XCTAssertTrue(plist.contains("com.apple.widgetkit-extension"))
        XCTAssertFalse(plist.contains("NSExtensionPrincipalClass"),
                       "WidgetKit extensions are driven by @main on a WidgetBundle")
    }

    func testLiveActivitySharesTheAppGroup() throws {
        let entitlements = try read("Platform/KlyxSignLiveActivity.entitlements")
        XCTAssertTrue(entitlements.contains("group.com.klyxsign.app"),
                      "the extension must share the app group declared in Config/KlyxSign.entitlements")
    }

    func testSharedAttributesFileIsCompiledIntoBothTargets() throws {
        let yml = try read("project.yml")
        let shared = "Platform/KlyxJobAttributes.swift"
        XCTAssertTrue(yml.contains(shared), "the attributes type must be listed for shared compilation")
        // ActivityKit needs the same declaration on both sides; the app cannot import the
        // extension, so the file has to be inside the app target's source list.
        let appSection = yml.components(separatedBy: "KlyxSignLiveActivity:").first ?? ""
        XCTAssertTrue(appSection.contains(shared), "\(shared) must also be in the app target")
    }

    // MARK: - Identity constants

    func testBundleAndGroupAreConsistentAcrossTheProject() throws {
        let bundle = "com.klyxsign.app"
        let group = "group.com.klyxsign.app"
        XCTAssertTrue(try read("project.yml").contains("PRODUCT_BUNDLE_IDENTIFIER: \(bundle)"))
        XCTAssertTrue(try read("Config/KlyxSign.entitlements").contains(group))
        XCTAssertTrue(try read("Config/Info.plist").contains(bundle))
        XCTAssertTrue(try read("KlyxSign/Shared/KlyxEnvironment.swift").contains("\"\(bundle)\""))
        XCTAssertTrue(try read("KlyxSign/Shared/KlyxEnvironment.swift").contains("\"\(group)\""))
    }

    func testBrandIsNeverTransposed() throws {
        // The typo class this repo hit for real: kylxsign instead of klyxsign.
        var files = fileListRecursive("KlyxSign") + fileListRecursive("Platform")
        files += ["project.yml", "Config/Info.plist", "Config/KlyxSign.entitlements"]
        for file in files {
            let source = (try? read(file)) ?? ""
            XCTAssertFalse(source.contains("kylxsign"), "\(file) contains a transposed brand")
        }
    }

    // MARK: - Safe Mode

    func testSafeModeDrivesTheKeysTheSandboxActuallyReads() throws {
        let guardSource = try read("KlyxSign/App/SafeModeGuard.swift")
        for key in ["dontLoadTweakLoader", "dontInjectTweakLoader"] {
            XCTAssertTrue(guardSource.contains(key), "SafeModeGuard must set \(key)")
        }
        // Those keys are read by the vendored bootstrap; if a re-vendor renames them the
        // guard silently stops working, so pin the reader.
        let bootstrap = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCBootstrap.m")
        for key in ["dontLoadTweakLoader", "dontInjectTweakLoader"] {
            XCTAssertTrue(bootstrap.contains(key), "LCBootstrap.m no longer reads \(key)")
        }
    }

    // MARK: - Small file helpers

    /// Every .swift path under a directory, relative to the checkout root, sorted.
    private func fileListRecursive(_ directory: String) -> [String] {
        let base = root.appendingPathComponent(directory)
        let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
        var out: [String] = []
        while let url = walker?.nextObject() as? URL where url.pathExtension == "swift" {
            out.append(url.path.replacingOccurrences(of: root.path + "/", with: ""))
        }
        return out.sorted()
    }

    private func fileList(_ directory: String, suffix: String) -> [String] {
        let root = root.appendingPathComponent(directory)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasSuffix(suffix) }.map { "\(directory)/\($0)" }.sorted()
    }

    /// String literals in a Swift source, ignoring line comments.
    private func stringLiterals(in source: String) -> [String] {
        var out: [String] = []
        for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            guard !text.trimmingCharacters(in: .whitespaces).hasPrefix("//") else { continue }
            var current = ""
            var inside = false
            var escaped = false
            for character in text {
                if escaped { current.append(character); escaped = false; continue }
                if character == "\\" && inside { escaped = true; continue }
                if character == "\"" { if inside { out.append(current); current = "" }; inside.toggle(); continue }
                if inside { current.append(character) }
            }
        }
        return out
    }
}
