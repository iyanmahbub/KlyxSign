//
//  GuestAppInfo.swift
//  KlyxSign/Services/GuestRuntime
//
//  First-party Swift model and filesystem layout for installed guest `.app`
//  bundles and their isolated sandbox containers (`LCAppInfo.plist` compatible).
//

import Foundation
import KlyxShared

enum GuestContainerPaths {

    static var docPath: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents", isDirectory: true)
    }

    static var bundlePath: URL {
        docPath.appendingPathComponent("Applications", isDirectory: true)
    }

    static var dataPath: URL {
        docPath
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Application", isDirectory: true)
    }

    static var tweakPath: URL {
        docPath.appendingPathComponent("Tweaks", isDirectory: true)
    }

    static var appGroupRoot: URL? {
        FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: Klyx.appGroupID)?
            .appendingPathComponent("LiveContainer", isDirectory: true)
    }

    static var sharedBundlePath: URL {
        (appGroupRoot ?? docPath).appendingPathComponent("Applications", isDirectory: true)
    }

    static var sharedDataPath: URL {
        (appGroupRoot ?? docPath)
            .appendingPathComponent("Data", isDirectory: true)
            .appendingPathComponent("Application", isDirectory: true)
    }

    static var sharedTweakPath: URL {
        (appGroupRoot ?? docPath).appendingPathComponent("Tweaks", isDirectory: true)
    }

    static func ensureDirectoriesExist() {
        let fm = FileManager.default
        let privateDirs = [bundlePath, dataPath, tweakPath]
        for dir in privateDirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        if appGroupRoot != nil {
            let sharedDirs = [sharedBundlePath, sharedDataPath, sharedTweakPath]
            for dir in sharedDirs {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }
}

final class GuestAppInfo: Identifiable, Equatable {

    let bundleURL: URL
    let relativeBundlePath: String
    var isShared: Bool

    var dataUUID: String?
    var dontLoadTweakLoader: Bool
    var dontInjectTweakLoader: Bool
    var isHidden: Bool
    var isLocked: Bool
    var doSymlinkInbox: Bool
    var bypassAssertBarrierOnQueue: Bool
    var signerChoice: Int
    var orientationLock: Int
    var tweakFolder: String?
    var selectedLanguage: String?
    private var rawMetadata: [String: Any]
    private let infoPlist: [String: Any]

    var id: String {
        "\(isShared ? "shared" : "private"):\(relativeBundlePath)"
    }

    init?(bundlePath: String, isShared: Bool = false) {
        let url = URL(fileURLWithPath: bundlePath, isDirectory: true)
        let infoURL = url.appendingPathComponent("Info.plist")
        guard let infoData = try? Data(contentsOf: infoURL),
              let plistObj = try? PropertyListSerialization.propertyList(from: infoData, format: nil),
              let plist = plistObj as? [String: Any] else {
            return nil
        }

        self.bundleURL = url
        self.relativeBundlePath = url.lastPathComponent
        self.infoPlist = plist

        let metaURL = url.appendingPathComponent("LCAppInfo.plist")
        let loadedMeta: [String: Any]
        if let metaData = try? Data(contentsOf: metaURL),
           let metaObj = try? PropertyListSerialization.propertyList(from: metaData, format: nil),
           let dict = metaObj as? [String: Any] {
            loadedMeta = dict
        } else {
            loadedMeta = [:]
        }

        self.rawMetadata = loadedMeta
        self.isShared = (loadedMeta["isShared"] as? Bool) ?? isShared
        self.dataUUID = loadedMeta["dataUUID"] as? String
        self.dontLoadTweakLoader = (loadedMeta["dontLoadTweakLoader"] as? Bool) ?? false
        self.dontInjectTweakLoader = (loadedMeta["dontInjectTweakLoader"] as? Bool) ?? false
        self.isHidden = (loadedMeta["isHidden"] as? Bool) ?? false
        self.isLocked = (loadedMeta["isLocked"] as? Bool) ?? false
        self.doSymlinkInbox = (loadedMeta["doSymlinkInbox"] as? Bool) ?? false
        self.bypassAssertBarrierOnQueue = (loadedMeta["bypassAssertBarrierOnQueue"] as? Bool) ?? false
        self.signerChoice = (loadedMeta["signer"] as? Int) ?? 0
        self.orientationLock = (loadedMeta["orientationLock"] as? Int) ?? 0
        self.tweakFolder = loadedMeta["tweakFolder"] as? String
        self.selectedLanguage = loadedMeta["selectedLanguage"] as? String
    }

    static func == (lhs: GuestAppInfo, rhs: GuestAppInfo) -> Bool {
        lhs.bundleURL.standardizedFileURL == rhs.bundleURL.standardizedFileURL
    }

    func bundleIdentifier() -> String? {
        infoPlist["CFBundleIdentifier"] as? String
    }

    func displayName() -> String? {
        if let display = infoPlist["CFBundleDisplayName"] as? String, !display.isEmpty {
            return display
        }
        if let name = infoPlist["CFBundleName"] as? String, !name.isEmpty {
            return name
        }
        return bundleURL.deletingPathExtension().lastPathComponent
    }

    func version() -> String? {
        if let short = infoPlist["CFBundleShortVersionString"] as? String, !short.isEmpty {
            return short
        }
        return infoPlist["CFBundleVersion"] as? String
    }

    func executableName() -> String? {
        infoPlist["CFBundleExecutable"] as? String
    }

    func bundlePath() -> String {
        bundleURL.path
    }

    func urlSchemes() -> [String] {
        guard let urlTypes = infoPlist["CFBundleURLTypes"] as? [[String: Any]] else {
            return []
        }
        var result: [String] = []
        for entry in urlTypes {
            if let schemes = entry["CFBundleURLSchemes"] as? [String] {
                for scheme in schemes where !scheme.isEmpty && !result.contains(scheme) {
                    result.append(scheme)
                }
            }
        }
        return result
    }

    func sandboxRootURL() -> URL {
        let uuid = resolvedDataUUID()
        let root = isShared ? GuestContainerPaths.sharedDataPath : GuestContainerPaths.dataPath
        return root.appendingPathComponent(uuid, isDirectory: true)
    }

    @discardableResult
    func resolvedDataUUID() -> String {
        if let existing = dataUUID, !existing.isEmpty {
            return existing
        }
        let generated = UUID().uuidString
        dataUUID = generated
        save()
        return generated
    }

    func resolvedIconFileURL() -> URL? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let icons = infoPlist["CFBundleIcons"] as? [String: Any],
           let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: files.reversed())
        }
        if let legacyFiles = infoPlist["CFBundleIconFiles"] as? [String] {
            candidates.append(contentsOf: legacyFiles.reversed())
        }
        candidates.append(contentsOf: ["AppIcon60x60@3x.png", "AppIcon60x60@2x.png", "AppIcon.png", "Icon.png"])

        let suffixes = ["@3x.png", "@2x.png", ".png", ""]
        for base in candidates {
            for suffix in suffixes {
                let fileURL = bundleURL.appendingPathComponent(base + suffix)
                if fm.fileExists(atPath: fileURL.path) {
                    return fileURL
                }
            }
        }
        return nil
    }

    func save() {
        rawMetadata["isShared"] = isShared
        if let dataUUID {
            rawMetadata["dataUUID"] = dataUUID
        }
        rawMetadata["dontLoadTweakLoader"] = dontLoadTweakLoader
        rawMetadata["dontInjectTweakLoader"] = dontInjectTweakLoader
        rawMetadata["isHidden"] = isHidden
        rawMetadata["isLocked"] = isLocked
        rawMetadata["doSymlinkInbox"] = doSymlinkInbox
        rawMetadata["bypassAssertBarrierOnQueue"] = bypassAssertBarrierOnQueue
        rawMetadata["signer"] = signerChoice
        rawMetadata["orientationLock"] = orientationLock
        if let tweakFolder, !tweakFolder.isEmpty {
            rawMetadata["tweakFolder"] = tweakFolder
        } else {
            rawMetadata.removeValue(forKey: "tweakFolder")
        }
        if let selectedLanguage, !selectedLanguage.isEmpty {
            rawMetadata["selectedLanguage"] = selectedLanguage
        } else {
            rawMetadata.removeValue(forKey: "selectedLanguage")
        }

        let metaURL = bundleURL.appendingPathComponent("LCAppInfo.plist")
        if let serialized = try? PropertyListSerialization.data(
            fromPropertyList: rawMetadata,
            format: .xml,
            options: 0
        ) {
            try? serialized.write(to: metaURL, options: .atomic)
        }
    }
}
