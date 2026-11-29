//
//  WorkingCopyStripper.swift
//  KlyxSign/Services
//
//  Applies per-attempt `SigningOverrides` strictly to an extracted temporary working
//  copy before signing. Never opens or modifies the user's original imported IPA.
//

import Foundation
import KlyxShared

struct WorkingCopyStripResult: Equatable {
    var removedExtensions: [String]
    var removedWatchApps: [String]
    var strippedAppGroups: [String]
    /// Temporary XML entitlements override passed to SayoCore when App Groups are stripped.
    var overrideEntitlementsURL: URL?
}

struct PreparedWorkingCopy {
    let tree: URL
    let appBundle: URL
    let receipt: ReviewedIPA
    let stripResult: WorkingCopyStripResult
}

enum WorkingCopyStripper {
    static let appGroupsEntitlementKey = "com.apple.security.application-groups"

    /// Copies & extracts `originalIPA` into a fresh working copy under `scratchDirectory`,
    /// then applies `overrides` only inside that working copy.
    static func prepareWorkingCopy(from originalIPA: URL,
                                   into scratchDirectory: URL,
                                   overrides: SigningOverrides,
                                   expectedSHA256: Data? = nil) throws -> PreparedWorkingCopy {
        let fm = FileManager.default
        let tree = scratchDirectory.appendingPathComponent("input", isDirectory: true)
        try fm.createDirectory(at: tree, withIntermediateDirectories: true)
        let receipt = try ArchiveSnapshot.extract(originalIPA, into: tree, expected: expectedSHA256)
        let appBundle = try SmartInstallRouter.rootApp(in: tree)
        let result = try apply(overrides, to: appBundle, scratchDirectory: scratchDirectory)
        return PreparedWorkingCopy(tree: tree, appBundle: appBundle, receipt: receipt, stripResult: result)
    }

    /// Mutates only the extracted `.app` working copy according to `overrides`.
    static func apply(_ overrides: SigningOverrides,
                      to appBundle: URL,
                      scratchDirectory: URL) throws -> WorkingCopyStripResult {
        var removedExtensions: [String] = []
        var removedWatchApps: [String] = []
        var strippedAppGroups: [String] = []
        var overrideEntitlementsURL: URL?

        if overrides.stripAppExtensions {
            removedExtensions = try stripExtensions(in: appBundle)
        }

        if overrides.stripWatchApp {
            removedWatchApps = try stripWatchApps(in: appBundle)
        }

        if overrides.stripAppGroups {
            strippedAppGroups = try stripAppGroups(in: appBundle)
            overrideEntitlementsURL = try writeAppGroupsStripPlist(in: scratchDirectory)
        }

        return WorkingCopyStripResult(
            removedExtensions: removedExtensions,
            removedWatchApps: removedWatchApps,
            strippedAppGroups: strippedAppGroups,
            overrideEntitlementsURL: overrideEntitlementsURL
        )
    }

    // MARK: - Component strippers

    private static func stripExtensions(in appBundle: URL) throws -> [String] {
        let fm = FileManager.default
        var removed: [String] = []
        for folder in ["PlugIns", "Extensions"] {
            let dir = appBundle.appendingPathComponent(folder, isDirectory: true)
            guard fm.fileExists(atPath: dir.path) else { continue }
            let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            for item in items where item.pathExtension.lowercased() == "appex" {
                try fm.removeItem(at: item)
                removed.append("\(folder)/\(item.lastPathComponent)")
            }
            let remaining = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            if remaining.isEmpty {
                try? fm.removeItem(at: dir)
            }
        }
        return removed.sorted()
    }

    private static func stripWatchApps(in appBundle: URL) throws -> [String] {
        let fm = FileManager.default
        let dir = appBundle.appendingPathComponent("Watch", isDirectory: true)
        guard fm.fileExists(atPath: dir.path) else { return [] }
        var removed: [String] = []
        let items = try fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        for item in items where item.pathExtension.lowercased() == "app" {
            try fm.removeItem(at: item)
            removed.append("Watch/\(item.lastPathComponent)")
        }
        let remaining = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        if remaining.isEmpty {
            try? fm.removeItem(at: dir)
        }
        return removed.sorted()
    }

    private static func stripAppGroups(in appBundle: URL) throws -> [String] {
        let fm = FileManager.default
        var stripped = Set(IPAPreflightService.declaredAppGroups(in: appBundle))

        var candidateFiles = [appBundle.appendingPathComponent("archived-expanded-entitlements.xcent")]
        if let rootItems = try? fm.contentsOfDirectory(at: appBundle, includingPropertiesForKeys: nil) {
            candidateFiles += rootItems.filter { $0.pathExtension.lowercased() == "entitlements" }
        }

        for fileURL in candidateFiles where fm.fileExists(atPath: fileURL.path) {
            guard let data = try? Data(contentsOf: fileURL),
                  var plist = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
                continue
            }
            if let groups = plist.removeValue(forKey: appGroupsEntitlementKey) as? [String] {
                stripped.formUnion(groups)
            }
            let updated = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try updated.write(to: fileURL, options: .atomic)
        }

        return stripped.sorted()
    }

    private static func writeAppGroupsStripPlist(in scratchDirectory: URL) throws -> URL {
        let plistURL = scratchDirectory.appendingPathComponent("klyx-stripped-entitlements.plist")
        let payload: [String: Any] = [appGroupsEntitlementKey: [String]()]
        let xml = try PropertyListSerialization.data(fromPropertyList: payload, format: .xml, options: 0)
        try xml.write(to: plistURL, options: .atomic)
        return plistURL
    }
}
