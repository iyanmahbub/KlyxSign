//
//  RepositoryConsistencyTests.swift
//  KlyxSignTests
//
//  Source-tree contract tests verifying first-party engine invariants,
//  asset-catalog staging, hexagonal architecture boundaries, Live Activity
//  wiring, and bundle/app-group identity consistency.
//

import XCTest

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

    private static let sharedPortFiles = [
        "Packages/KlyxShared/Sources/KlyxShared/SigningPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/CatalogPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/ContainerPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/TransferPorts.swift",
        "Packages/KlyxShared/Sources/KlyxShared/SettingsPorts.swift",
        "Packages/KlyxDesignSystem/Sources/KlyxDesignSystem/ScreenFactoryPort.swift"
    ]

    private func read(_ relative: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
    }

    private func exists(_ relative: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(relative).path)
    }

    private func sharedPortSources() throws -> String {
        try Self.sharedPortFiles.map { try read($0) }.joined(separator: "\n")
    }

    // MARK: - First-Party Engine & License Invariants

    func testFirstPartyCoresPresentAndNoForeignTrees() {
        XCTAssertTrue(exists("LICENSE"))
        XCTAssertFalse(exists("Engines"), "Foreign engine trees must not exist")
        XCTAssertFalse(exists("NOTICE"), "Foreign notice files must not exist")
        for coreHeader in [
            "Core/KlyxDeviceLink/KlyxDeviceLink.h",
            "Core/KlyxMachO/KlyxMachO.h",
            "Core/KlyxMachO/KlyxZip.h",
            "Core/KlyxHook/KlyxHook.h",
            "Core/KlyxGuestRuntime/KlyxGuestLoader.h",
            "Core/KlyxGuestRuntime/KlyxSandboxHooks.h"
        ] {
            XCTAssertTrue(exists(coreHeader), "Missing first-party core header \(coreHeader)")
        }
    }

    func testUDIDRoundTripUsesTheRegisteredScheme() throws {
        let appState = try read("KlyxSign/Services/State/AppState.swift")
        let plist = try read("Config/Info.plist")
        XCTAssertTrue(appState.contains("Klyx.urlScheme"))
        XCTAssertTrue(appState.contains("\"udid\""))
        XCTAssertTrue(plist.contains("<string>klyxsign</string>"))
    }

    func testKeychainServiceIsDerivedFromTheBundleIdentifier() throws {
        let models = try read("KlyxSign/Services/State/SignerDomainModels.swift")
        XCTAssertTrue(models.contains("static let service = Klyx.bundleID"),
                      "the keychain service must follow the bundle id, not a literal")
        XCTAssertTrue(models.contains("kSecAttrService as String: service"),
                      "every keychain query must scope to that service")
    }

    func testSingleAssetCatalogOwnsAppIconAndAccent() throws {
        let yml = try read("project.yml")
        XCTAssertTrue(yml.contains("KlyxSign/Resources/Assets.xcassets"))
        XCTAssertTrue(exists("KlyxSign/Resources/Assets.xcassets/AppIcon.appiconset/Contents.json"))
        for name in ["AppIcon.png", "AppIconDark.png", "AppIconTinted.png",
                     "AppIconClear.png", "Brandmark.png", "Brand.png"] {
            XCTAssertTrue(exists("KlyxSign/Resources/Brand/\(name)"),
                          "brand art is source and must not live only in the generated catalog")
        }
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

    func testCertificateStorageKeysMatchGuestRuntime() throws {
        let guestStore = try read("KlyxSign/Services/GuestRuntime/GuestRuntimeStore.swift")
        let sync = try read("KlyxSign/Services/CertificateSyncService.swift")
        for key in ["KlyxCertificateData", "KlyxCertificatePassword", "KlyxCertificateDER", "KlyxCertificateKeyTag"] {
            XCTAssertTrue(guestStore.contains(key), "GuestRuntimeStore must read \(key)")
            XCTAssertTrue(sync.contains(key), "CertificateSyncService must write \(key)")
        }
        XCTAssertTrue(sync.contains("material = .p12(data: files.p12, password: files.password)"))
        XCTAssertTrue(sync.contains("kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly"))
        XCTAssertTrue(sync.contains("com.klyxsign.engine-credentials"))
        XCTAssertTrue(sync.contains("active-material"))
        XCTAssertTrue(sync.contains("try materialStore.store(encoded)"))
        XCTAssertFalse(sync.contains("defaults.set(data, forKey: Self.dataKey)"))
        XCTAssertFalse(sync.contains("defaults.set(password, forKey: Self.passwordKey)"))
    }

    // MARK: - Architectural boundary (hexagonal)

    private static let strictLayers = ["KlyxSign/Features", "Packages/KlyxDesignSystem/Sources"]

    private static let allowedImports: Set<String> = [
        "SwiftUI", "Foundation", "Combine", "CoreGraphics", "Charts",
        "UniformTypeIdentifiers", "AppIntents", "AppIntentsUI", "WidgetKit",
        "CoreTransferable", "Observation", "PhotosUI",
        "KlyxShared", "KlyxDesignSystem"
    ]

    private static let forbiddenSymbols = [
        "AppState", "CertificateImportCoordinator", "SharedModel", "DataManager",
        "RepoSource", "StoredCertificate",
        "GuestAppInfo", "GuestStore", "GuestRuntimeStore", "KlyxGuestLoader",
        "SourcesView", "LibraryView", "CertificatesView", "SettingsView",
        "BackgroundRenewalService", "CertificateSyncService", "LocalTransferService",
        "SmartInstallRouter", "EncryptedVaultService", "ScreenFactory",
        "Theme", "BrandMark"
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
                    XCTFail("\(file):\(line) names \(symbol); it must go through a KlyxShared port")
                }
            }
        }
    }

    func testEveryPortHasExactlyOneImplementation() throws {
        let ports = try sharedPortSources()
        let declared = stringLiterals(in: "")
            + ports.components(separatedBy: "protocol ")
                .dropFirst()
                .map { $0.prefix { $0.isLetter || $0.isNumber || $0 == "_" } }
                .map(String.init)
                .filter { !$0.isEmpty }
        XCTAssertGreaterThanOrEqual(declared.count, 8, "KlyxShared port files should declare the full port set")

        let hostFiles = fileListRecursive("KlyxSign").filter {
            !$0.hasPrefix("KlyxSign/Features") && !$0.hasPrefix("KlyxSign/Shared")
        }
        for port in declared {
            let implementers = hostFiles.filter { file in
                let source = (try? withoutComments(read(file))) ?? ""
                return source.range(of: "\\b(struct|final class|class|enum|actor)\\s+\\w+[^\\{\\n]*[:][^\\{\\n]*\\b\(port)\\b",
                                    options: .regularExpression) != nil
            }
            XCTAssertEqual(implementers.count, 1,
                           "\(port) must have exactly one implementation outside Features/; found \(implementers)")
        }
    }

    func testDependencyContainerWiresEveryPort() throws {
        let ports = try sharedPortSources()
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
        XCTAssertTrue(yml.contains("KlyxSignLiveActivity:"))
        XCTAssertTrue(yml.contains("PRODUCT_BUNDLE_IDENTIFIER: com.klyxsign.app.liveactivity"))
        XCTAssertTrue(yml.contains("com.apple.widgetkit-extension") || exists("Platform/Info.plist"))
        XCTAssertTrue(yml.contains("- target: KlyxSignLiveActivity"))
    }

    func testLiveActivityExtensionPointIsWidgetKit() throws {
        let plist = try read("Platform/Info.plist")
        XCTAssertTrue(plist.contains("com.apple.widgetkit-extension"))
        XCTAssertFalse(plist.contains("NSExtensionPrincipalClass"))
    }

    func testLiveActivitySharesTheAppGroup() throws {
        let entitlements = try read("Platform/KlyxSignLiveActivity.entitlements")
        XCTAssertTrue(entitlements.contains("group.com.klyxsign.app"))
    }

    func testSharedAttributesFileIsCompiledIntoBothTargets() throws {
        let yml = try read("project.yml")
        let shared = "Platform/KlyxJobAttributes.swift"
        XCTAssertTrue(yml.contains(shared))
        let appSection = yml.components(separatedBy: "\n  KlyxSignLiveActivity:").first ?? ""
        XCTAssertTrue(appSection.contains(shared))
    }

    // MARK: - Identity constants & Safe Mode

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
        var files = fileListRecursive("KlyxSign") + fileListRecursive("Packages") + fileListRecursive("Platform")
        files += ["project.yml", "Config/Info.plist", "Config/KlyxSign.entitlements"]
        for file in files {
            let source = (try? read(file)) ?? ""
            XCTAssertFalse(source.contains("kylxsign"), "\(file) contains a transposed brand")
        }
    }

    func testSafeModeDrivesGuestTweakBypass() throws {
        let guardSource = try read("KlyxSign/App/SafeModeGuard.swift")
        let loaderSource = try read("Core/KlyxGuestRuntime/KlyxGuestLoader.m")
        for key in ["dontLoadTweakLoader", "dontInjectTweakLoader"] {
            XCTAssertTrue(guardSource.contains(key), "SafeModeGuard must set \(key)")
        }
        XCTAssertTrue(loaderSource.contains("bypassTweaks"),
                      "KlyxGuestLoader.m must honor Safe Mode tweak bypass")
    }
}
