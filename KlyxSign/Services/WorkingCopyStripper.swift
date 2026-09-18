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
    /// Temporary XML entitlements override passed to the signing engine when App Groups are stripped.
    var overrideEntitlementsURL: URL?
}

struct PreparedWorkingCopy {
    let tree: URL
    let appBundle: URL
    let receipt: ReviewedIPA
    let stripResult: WorkingCopyStripResult
}

private struct NestedExtensionBundle {
    let bundleURL: URL
    let infoURL: URL
    var info: [String: Any]
    let bundleID: String
    let originalBundleID: String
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

    /// A wildcard profile can authorize nested extensions only when their
    /// application identifiers match its wildcard. Preserve already-authorized
    /// IDs; move any out-of-family .appex ID under the selected root ID.
    @discardableResult
    static func rewriteNestedBundleIdentifiers(in appBundle: URL,
                                               rootBundleID: String,
                                               teamID: String,
                                               profileApplicationIdentifier: String) throws -> [String] {
        guard profileApplicationIdentifier.hasSuffix(".*") else { return [] }
        guard let rootInfo = CodeSignerService.loadPropertyListDict(at: appBundle.appendingPathComponent("Info.plist")),
              let sourceRootBundleID = rootInfo["CFBundleIdentifier"] as? String,
              !sourceRootBundleID.isEmpty else {
            throw KlyxSignError("Cannot read the root bundle identifier before preparing nested extensions.")
        }
        let extensions = try nestedExtensionBundles(
            in: appBundle,
            sourceRootBundleID: sourceRootBundleID,
            rootBundleID: rootBundleID
        )

        // Reserve the root ID and every already-authorized unique extension ID
        // before rewriting anything, so iteration order cannot create collisions.
        var usedIdentifiers: Set<String> = [rootBundleID]
        var preservedExtensions = Set<URL>()
        for item in extensions {
            let isAuthorized = ProfileTarget.matches(
                pattern: profileApplicationIdentifier,
                identifier: "\(teamID).\(item.bundleID)"
            ) && isValidNestedBundleID(item.bundleID)
            if isAuthorized && usedIdentifiers.insert(item.bundleID).inserted {
                preservedExtensions.insert(item.bundleURL)
            }
        }

        var rewritten: [String] = []
        for item in extensions where preservedExtensions.contains(item.bundleURL) {
            guard item.bundleID != item.originalBundleID else { continue }
            let updated = try PropertyListSerialization.data(fromPropertyList: item.info, format: .xml, options: 0)
            try updated.write(to: item.infoURL, options: .atomic)
            rewritten.append("\(item.originalBundleID) → \(item.bundleID)")
        }
        for item in extensions where !preservedExtensions.contains(item.bundleURL) {
            let suffix = nestedBundleSuffix(
                bundleID: item.bundleID,
                sourceRootBundleID: sourceRootBundleID,
                fallbackName: item.bundleURL.deletingPathExtension().lastPathComponent,
                rootBundleID: rootBundleID
            )
            var candidate = "\(rootBundleID).\(suffix)"
            var disambiguator = 2
            while usedIdentifiers.contains(candidate) {
                let tail = String(disambiguator)
                let maxStemLength = 255 - rootBundleID.utf8.count - 1 - tail.utf8.count
                let stem = String(suffix.prefix(max(0, maxStemLength)))
                    .trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
                guard !stem.isEmpty else {
                    throw KlyxSignError("Cannot create a unique profile-authorized identifier for nested extension \(item.originalBundleID).")
                }
                candidate = "\(rootBundleID).\(stem)\(tail)"
                disambiguator += 1
            }
            guard isValidNestedBundleID(candidate),
                  ProfileTarget.matches(
                    pattern: profileApplicationIdentifier,
                    identifier: "\(teamID).\(candidate)"
                  ) else {
                throw KlyxSignError("Wildcard profile \(profileApplicationIdentifier) cannot authorize nested extension \(item.originalBundleID).")
            }

            var info = item.info
            info["CFBundleIdentifier"] = candidate
            rewriteCompanionIdentifiers(in: &info, oldRootID: sourceRootBundleID, newRootID: rootBundleID)
            let updated = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            try updated.write(to: item.infoURL, options: .atomic)
            usedIdentifiers.insert(candidate)
            rewritten.append("\(item.originalBundleID) → \(candidate)")
        }
        return rewritten
    }

    private static func nestedExtensionBundles(
        in appBundle: URL,
        sourceRootBundleID: String,
        rootBundleID: String
    ) throws -> [NestedExtensionBundle] {
        let fileManager = FileManager.default
        var extensions: [NestedExtensionBundle] = []
        for folder in ["PlugIns", "Extensions"] {
            let directory = appBundle.appendingPathComponent(folder, isDirectory: true)
            guard fileManager.fileExists(atPath: directory.path) else { continue }
            let bundles = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "appex" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for bundleURL in bundles {
                let infoURL = bundleURL.appendingPathComponent("Info.plist")
                let data = try Data(contentsOf: infoURL)
                guard var info = (try PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
                      let originalBundleID = info["CFBundleIdentifier"] as? String,
                      !originalBundleID.isEmpty else {
                    throw KlyxSignError("Cannot read the bundle identifier in \(bundleURL.lastPathComponent).")
                }
                let bundleID = remappedBundleIdentifier(
                    originalBundleID,
                    oldRootID: sourceRootBundleID,
                    newRootID: rootBundleID
                ) ?? originalBundleID
                if bundleID != originalBundleID {
                    info["CFBundleIdentifier"] = bundleID
                    rewriteCompanionIdentifiers(in: &info, oldRootID: sourceRootBundleID, newRootID: rootBundleID)
                }
                extensions.append(NestedExtensionBundle(
                    bundleURL: bundleURL,
                    infoURL: infoURL,
                    info: info,
                    bundleID: bundleID,
                    originalBundleID: originalBundleID
                ))
            }
        }
        return extensions
    }

    private static func isValidNestedBundleID(_ bundleID: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        guard !bundleID.isEmpty, bundleID.utf8.count <= 255 else { return false }
        return bundleID.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { component in
            !component.isEmpty && component.unicodeScalars.allSatisfy(allowed.contains)
        }
    }

    private static func nestedBundleSuffix(bundleID: String,
                                           sourceRootBundleID: String,
                                           fallbackName: String,
                                           rootBundleID: String) -> String {
        let rawSuffix: String
        if bundleID.hasPrefix(sourceRootBundleID + ".") {
            rawSuffix = String(bundleID.dropFirst(sourceRootBundleID.count + 1))
        } else {
            rawSuffix = bundleID.split(separator: ".").last.map(String.init) ?? fallbackName
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-")
        let cleanComponents = { (value: String) in
            value.split(separator: ".").map { component in
                String(component.lowercased().unicodeScalars.filter { allowed.contains($0) })
            }.filter { !$0.isEmpty }
        }
        var components = cleanComponents(rawSuffix)
        if components.isEmpty { components = cleanComponents(fallbackName) }
        if components.isEmpty { components = ["extension"] }

        let maxSuffixLength = 255 - rootBundleID.utf8.count - 1
        guard maxSuffixLength > 0 else { return "" }
        var suffix = components.joined(separator: ".")
        if suffix.utf8.count > maxSuffixLength {
            suffix = String(suffix.prefix(maxSuffixLength)).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        }
        return suffix
    }

    private static func remappedBundleIdentifier(
        _ identifier: String,
        oldRootID: String,
        newRootID: String
    ) -> String? {
        let targetIsNestedUnderSource = newRootID.hasPrefix(oldRootID + ".")
        if targetIsNestedUnderSource,
           identifier == newRootID || identifier.hasPrefix(newRootID + ".") {
            return nil
        }
        if identifier == oldRootID { return newRootID }
        guard identifier.hasPrefix(oldRootID + ".") else { return nil }
        return newRootID + String(identifier.dropFirst(oldRootID.count))
    }

    private static func rewriteCompanionIdentifiers(in info: inout [String: Any],
                                                    oldRootID: String,
                                                    newRootID: String) {
        if let companion = info["WKCompanionAppBundleIdentifier"] as? String,
           let remapped = remappedBundleIdentifier(companion, oldRootID: oldRootID, newRootID: newRootID) {
            info["WKCompanionAppBundleIdentifier"] = remapped
        }
        guard var extensionDict = info["NSExtension"] as? [String: Any],
              var attributes = extensionDict["NSExtensionAttributes"] as? [String: Any],
              let watchAppID = attributes["WKAppBundleIdentifier"] as? String,
              let remapped = remappedBundleIdentifier(watchAppID, oldRootID: oldRootID, newRootID: newRootID) else {
            return
        }
        attributes["WKAppBundleIdentifier"] = remapped
        extensionDict["NSExtensionAttributes"] = attributes
        info["NSExtension"] = extensionDict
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
