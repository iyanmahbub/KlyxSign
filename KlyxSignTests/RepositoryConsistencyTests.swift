//
//  RepositoryConsistencyTests.swift
//  KlyxSignTests
//
//  The second half of the source-tree contract tests (RepositoryIntegrityTests.swift
//  holds the first). The split is purely size: both halves assert the same kind of
//  claim -- an agreement between two of this repo's own files that a re-vendor, a
//  rename, or an edit can silently break while the build stays green.
//
//  Point KLYX_SRCROOT at the checkout, or they fall back to the test bundle's ancestors.
//

import XCTest

// MARK: - Locating the checkout and small file helpers
//
// File-scope rather than class members: the consistency class below is long enough
// to brush `type_body_length`, and every test method in this file (and any future
// split of it) shares these.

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

/// Every .swift path under a directory, relative to the checkout root, sorted.
private func fileListRecursive(_ directory: String) -> [String] {
    let base = root.appendingPathComponent(directory)
    let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
    var out: [String] = []
    while let item = walker?.nextObject() as? URL {
        guard item.pathExtension == "swift" else { continue }
        out.append(item.path.replacingOccurrences(of: root.path + "/", with: ""))
    }
    return out.sorted()
}

private func fileList(_ directory: String, suffix: String) -> [String] {
    let base = root.appendingPathComponent(directory)
    let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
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

@MainActor
final class RepositoryConsistencyTests: XCTestCase {

    // MARK: - Locating the checkout

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(relative).path)
    }

    // MARK: - Identity invariants
    //
    // The app builds on two upstream projects. These tests pin the line
    // between what may be renamed (what a user sees) and what may not (attribution
    // and things compiled code looks up by name). They also pin the fixes that were
    // needed to make the rename coherent, so a re-vendor cannot quietly undo them.

    func testAttributionIsPreserved() throws {
        // Renaming an app does not remove the licence obligations of its sources.
        let settings = try read("Engines/KlyxSignerUI/Sources/SignerSettingsView.swift")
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
                     "Engines/KlyxSandbox/litehook/external/include/dyld_cache_format.h"] {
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
        // project.yml excludes the signer copy of that file. Both sides must stay
        // in sync.
        let yml = try read("project.yml")
        for lang in ["ar", "de", "es", "fr", "it", "ja", "ru", "tr"] {
            XCTAssertTrue(yml.contains("\"\(lang).lproj/InfoPlist.strings\""),
                          "project.yml must exclude \(lang).lproj/InfoPlist.strings to avoid a duplicate output")
        }
    }

    func testSignerTableKeepsItsOwnName() throws {
        // Xcode 16 refuses to compile Localizable.xcstrings beside .strings
        // tables of the same name. Tools/klyx-prepare.sh renames the signer's
        // per-language tables to Signer.strings and the presentation pass points
        // LocalizationManager at that table; the sandbox catalog keeps the
        // Localizable name its 339 `lc.*` keys resolve through.
        XCTAssertEqual(fileList("Engines/KlyxSignerUI/Resources/en.lproj", suffix: ".strings"),
                       ["Engines/KlyxSignerUI/Resources/en.lproj/Signer.strings"],
                       "the signer's table must be renamed to Signer.strings and the old name dropped")
        let manager = try read("Engines/KlyxSignerUI/Sources/Localization.swift")
        XCTAssertTrue(manager.contains("table: \"Signer\""),
                      "LocalizationManager must read the Signer table, not Localizable")
        let catalog = try read("Engines/KlyxSandbox/Resources/Localizable.xcstrings")
        XCTAssertTrue(catalog.contains("\"lc.appBanner.addToHomeScreen\""),
                      "the sandbox's own catalog keys must be intact")
    }

    func testSingleAssetCatalogOwnsAppIconAndAccent() throws {
        // Two catalogs both defining AppIcon would collide in actool; the app
        // compiles exactly one, staged by Tools/stage-assets.py.
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("KlyxSign/Resources/Assets.xcassets"))
        XCTAssertTrue(yml.contains("\"Assets.xcassets/**\""), "upstream catalogs must be excluded")
        XCTAssertTrue(exists("KlyxSign/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"))
        // The brand source carries the four appearances plus the transparent
        // emblem and the master; the generated catalog is always a copy.
        for name in ["AppIcon.png", "AppIconDark.png", "AppIconTinted.png",
                     "AppIconClear.png", "Brandmark.png", "Brand.png"] {
            XCTAssertTrue(exists("KlyxSign/Resources/Brand/\(name)"),
                          "brand art is source and must not live only in the generated catalog")
        }
        // Nothing in the brand surface may pin a resolution by name: the folder
        // keeps appearance names, and the App Store schema square is staging's
        // business, not a filename. Superseded names must not come back either.
        let brandFiles = try FileManager.default.contentsOfDirectory(
            atPath: root.appendingPathComponent("KlyxSign/Resources/Brand").path)
        for name in brandFiles {
            XCTAssertFalse(name.contains("1024"),
                           "brand file \(name) pins a resolution in its name")
            XCTAssertFalse(["AppIconDrawn", "Brandmaster"].contains { name.hasPrefix($0) },
                           "superseded brand file \(name) must stay removed")
        }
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

    func testCertificateStorageKeysUseDeviceOnlyKeychainAcrossSandboxAndHost() throws {
        let lcUtils = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m")
        let lcUtilsHeader = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.h")
        let lcShared = try read("Engines/KlyxSandbox/LiveContainer/LCSharedUtils.m")
        let lcSettings = try read("Engines/KlyxSandbox/LiveContainerSwiftUI/Views/Settings/LCSettingsView.swift")
        let shim = try read("KlyxSign/Services/KlyxSignerShim.m")
        let sync = try read("KlyxSign/Services/CertificateSyncService.swift")

        XCTAssertTrue(lcUtils.contains("[ZSigner certificateData]"))
        XCTAssertTrue(lcUtils.contains("[ZSigner setCertificateData:data password:password]"))
        XCTAssertTrue(lcUtilsHeader.contains("setCertificateData:(nullable NSData *)data"))
        XCTAssertTrue(lcUtils.contains("[ZSigner setCertificatePassword:certPassword]"))
        XCTAssertTrue(lcSettings.contains("LCUtils.setCertificateData(certificateData, password:"))
        XCTAssertFalse(lcSettings.contains("appGroupUserDefault.set(certificateData, forKey: \"LCCertificateData\")"))
        XCTAssertFalse(lcSettings.contains("appGroupUserDefault.set(certificatePassword, forKey: \"LCCertificatePassword\")"))
        XCTAssertFalse(lcSettings.contains("appGroupUserDefault.set(password, forKey: \"LCCertificatePassword\")"))
        XCTAssertTrue(lcShared.contains("[ZSigner certificatePassword]"))
        for key in ["LCCertificateData", "LCCertificatePassword", "LCCertificateDER", "LCCertificateKeyTag"] {
            XCTAssertTrue(shim.contains(key))
            XCTAssertTrue(sync.contains(key))
        }
        XCTAssertTrue(sync.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
        XCTAssertTrue(shim.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
        XCTAssertTrue(sync.contains("com.klyxsign.engine-credentials"))
        XCTAssertTrue(shim.contains("com.klyxsign.engine-credentials"))
        XCTAssertTrue(sync.contains("active-material"))
        XCTAssertTrue(shim.contains("active-material"))
        XCTAssertTrue(sync.contains("format: .binary"))
        XCTAssertTrue(shim.contains("NSPropertyListBinaryFormat_v1_0"))
        XCTAssertTrue(sync.contains("try materialStore.store(encoded)"))
        XCTAssertFalse(sync.contains("defaults.set(data, forKey: Self.dataKey)"))
        XCTAssertFalse(sync.contains("defaults.set(password, forKey: Self.passwordKey)"))
    }

    // MARK: - Architectural boundary (hexagonal)

    /// Mirrors Tools/klyx-arch-check.py. The Python script runs in CI on Linux too; these
    /// cases make the same failure visible in Xcode, next to the code it protects.
    private static let strictLayers = ["KlyxSign/Features", "Packages/KlyxDesignSystem/Sources"]

    private static let allowedImports: Set<String> = [
        "SwiftUI", "Foundation", "Combine", "CoreGraphics", "Charts",
        "UniformTypeIdentifiers", "AppIntents", "AppIntentsUI", "WidgetKit",
        "CoreTransferable", "Observation", "PhotosUI",
        "KlyxShared", "KlyxDesignSystem"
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
        "SayoType", "BrandMark"
    ]

    private static let forbiddenSystemAPIs = [
        "FileManager", "UserDefaults", "Keychain", "SecItem", "UIApplication",
        "URLSession", "CryptoKit"
    ]

    private func strictLayerFiles() -> [String] {
        var out: [String] = []
        for directory in Self.strictLayers {
            let base = root.appendingPathComponent(directory)
            let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)
            while let item = walker?.nextObject() as? URL {
                guard item.pathExtension == "swift" else { continue }
                out.append(item.path.replacingOccurrences(of: root.path + "/", with: ""))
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
                let pattern = "(?<![\\w.])\(NSRegularExpression.escapedPattern(for: symbol))\\b"
                if let range = source.range(of: pattern, options: .regularExpression) {
                    let line = source[source.startIndex..<range.lowerBound].filter { $0 == "\n" }.count + 1
                    XCTFail("\(file):\(line) names \(symbol); it must go through a port in Shared/Ports.swift")
                }
            }
        }
    }

    func testEveryPortHasExactlyOneImplementation() throws {
        let ports = try [
            read("Packages/KlyxShared/Sources/KlyxShared/Ports.swift"),
            read("Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/ScreenFactoryPort.swift")
        ].joined(separator: "\n")
        let declared = stringLiterals(in: "")
            + ports.components(separatedBy: "protocol ")
                .dropFirst()
                .map { $0.prefix { $0.isLetter || $0.isNumber || $0 == "_" } }
                .map(String.init)
                .filter { !$0.isEmpty }
        XCTAssertGreaterThanOrEqual(declared.count, 8, "Ports.swift should declare the full port set")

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
        let ports = try [
            read("Packages/KlyxShared/Sources/KlyxShared/Ports.swift"),
            read("Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/ScreenFactoryPort.swift")
        ].joined(separator: "\n")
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
        let appSection = yml.components(separatedBy: "\n  KlyxSignLiveActivity:").first ?? ""
        XCTAssertTrue(appSection.contains(shared), "\(shared) must also be in the app target")
    }

    // MARK: - Identity constants

    func testBundleAndGroupAreConsistentAcrossTheProject() throws {
        let bundle = "com.klyxsign.app"
        let group = "group.com.klyxsign.app"
        XCTAssertTrue(try read("project.yml").contains("PRODUCT_BUNDLE_IDENTIFIER: \(bundle)"))
        XCTAssertTrue(try read("Config/KlyxSign.entitlements").contains(group))
        XCTAssertTrue(try read("Config/Info.plist").contains(bundle))
        XCTAssertTrue(try read("Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift").contains("\"\(bundle)\""))
        XCTAssertTrue(try read("Packages/KlyxShared/Sources/KlyxShared/KlyxEnvironment.swift").contains("\"\(group)\""))
    }

    func testBrandIsNeverTransposed() throws {
        // The typo class this repo hit for real: kylxsign instead of klyxsign.
        var files = fileListRecursive("KlyxSign") + fileListRecursive("Packages") + fileListRecursive("Platform")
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
        let bootstrap = try read("Engines/KlyxSandbox/LiveContainer/LCBootstrap.m")
        for key in ["dontLoadTweakLoader", "dontInjectTweakLoader"] {
            XCTAssertTrue(bootstrap.contains(key), "LCBootstrap.m no longer reads \(key)")
        }
    }
}
