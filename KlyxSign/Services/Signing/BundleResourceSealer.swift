//
//  BundleResourceSealer.swift
//  KlyxSign/Services/Signing
//
//  First-party `_CodeSignature/CodeResources` v1+v2 property list builder and
//  provisioning entitlement resolver for iOS `.app`, `.appex`, and `.framework`
//  bundles.
//

import CryptoKit
import Foundation

struct NestedCodeSeal: Sendable {
    /// Path relative to parent bundle root (e.g. `"Frameworks/ExampleKit.framework"`).
    var relativePath: String
    /// First 20 bytes of `SHA256(CodeDirectory)` of the signed nested object.
    var cdHash20: Data
}

enum BundleResourceSealer {

    private static let nestedContainers: Set<String> = [
        "Frameworks",
        "SharedFrameworks",
        "PlugIns",
        "Extensions",
        "Plug-ins",
        "PlugInKit",
        "XPCServices",
        "Helpers",
        "MacOS"
    ]

    static let rulesV1: [String: Any] = [
        "^": true,
        "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
        "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
        "^Base\\.lproj/": ["weight": 1010.0],
        "^version.plist$": true
    ]

    static let rulesV2: [String: Any] = [
        ".*\\.dSYM($|/)": ["weight": 11.0],
        "^(.*/)?\\.DS_Store$": ["omit": true, "weight": 2000.0],
        "^(Frameworks|SharedFrameworks|PlugIns|Plug-ins|XPCServices|Helpers|MacOS|Library/(Automator|Spotlight|LoginItems))/": [
            "nested": true,
            "weight": 10.0
        ],
        "^.*": true,
        "^.*\\.lproj/": ["optional": true, "weight": 1000.0],
        "^.*\\.lproj/locversion.plist$": ["omit": true, "weight": 1100.0],
        "^Base\\.lproj/": ["weight": 1010.0],
        "^Info\\.plist$": ["omit": true, "weight": 20.0],
        "^PkgInfo$": ["omit": true, "weight": 20.0],
        "^embedded\\.provisionprofile$": ["weight": 20.0],
        "^version\\.plist$": ["weight": 20.0]
    ]

    static func writeCodeResources(
        for bundleURL: URL,
        executableName: String,
        nestedSeals: [NestedCodeSeal]
    ) throws -> Data {
        let fm = FileManager.default
        let resolvedBundle = bundleURL.resolvingSymlinksInPath()
        let prefixPath = resolvedBundle.path.hasSuffix("/")
            ? resolvedBundle.path
            : resolvedBundle.path + "/"

        var filesV1: [String: Any] = [:]
        var filesV2: [String: Any] = [:]

        let nestedMap = Dictionary(
            nestedSeals.map { ($0.relativePath, $0.cdHash20) },
            uniquingKeysWith: { _, latest in latest }
        )
        for (relNested, cdHash) in nestedMap {
            let cdHashHex = cdHash.map { String(format: "%02x", $0) }.joined()
            filesV2[relNested] = [
                "cdhash": cdHash,
                "requirement": "cdhash H\"\(cdHashHex)\""
            ]
        }

        if let enumerator = fm.enumerator(
            at: resolvedBundle,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) {
            for case let itemURL as URL in enumerator {
                let itemPath = itemURL.path
                guard itemPath.hasPrefix(prefixPath) else { continue }
                let relPath = String(itemPath.dropFirst(prefixPath.count))
                if relPath.isEmpty { continue }

                // Always exclude root `_CodeSignature` and the bundle's own main binary.
                if relPath == "_CodeSignature" || relPath.hasPrefix("_CodeSignature/") {
                    enumerator.skipDescendants()
                    continue
                }
                if relPath == executableName || relPath == "Info.plist" || relPath == "PkgInfo" {
                    continue
                }
                if relPath == ".DS_Store" || relPath.hasSuffix("/.DS_Store") {
                    continue
                }
                if relPath.hasSuffix(".lproj/locversion.plist") {
                    continue
                }

                let values = try? itemURL.resourceValues(
                    forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
                )
                if values?.isSymbolicLink == true {
                    if let dest = try? fm.destinationOfSymbolicLink(atPath: itemPath),
                       !isUnderNestedContainer(relPath) {
                        filesV2[relPath] = ["symlink": dest]
                    }
                    continue
                }
                guard values?.isRegularFile == true else {
                    continue
                }

                let fileBytes = try Data(contentsOf: itemURL, options: [.mappedIfSafe])
                let sha1Digest = Data(Insecure.SHA1.hash(data: fileBytes))
                let isOptionalLproj = isOptionalLocalizationPath(relPath)

                if isOptionalLproj {
                    filesV1[relPath] = ["hash": sha1Digest, "optional": true]
                } else {
                    filesV1[relPath] = sha1Digest
                }

                // v2 rules mark nested code containers as `nested: true`.
                if isUnderNestedContainer(relPath) {
                    continue
                }

                let sha256Digest = Data(SHA256.hash(data: fileBytes))
                if isOptionalLproj {
                    filesV2[relPath] = ["hash2": sha256Digest, "optional": true]
                } else {
                    filesV2[relPath] = ["hash2": sha256Digest]
                }
            }
        }

        let plistDict: [String: Any] = [
            "files": filesV1,
            "files2": filesV2,
            "rules": rulesV1,
            "rules2": rulesV2
        ]
        let xmlData = try PropertyListSerialization.data(
            fromPropertyList: plistDict,
            format: .xml,
            options: 0
        )

        let codeSigDir = bundleURL.appendingPathComponent("_CodeSignature", isDirectory: true)
        try fm.createDirectory(at: codeSigDir, withIntermediateDirectories: true)
        let outURL = codeSigDir.appendingPathComponent("CodeResources")
        try xmlData.write(to: outURL, options: [.atomic])
        return xmlData
    }

    // MARK: - Entitlements Adaptation

    static func resolveEntitlements(
        profile: ProvisioningProfileDocument?,
        overrideEntitlements: [String: Any]?,
        bundleIdentifier: String,
        teamIdentifier: String
    ) -> [String: Any] {
        var merged = profile?.entitlements ?? [:]
        if let overrideEntitlements {
            for (key, value) in overrideEntitlements {
                if let arrayVal = value as? [Any], arrayVal.isEmpty,
                   key == "com.apple.security.application-groups" {
                    merged.removeValue(forKey: key)
                } else {
                    merged[key] = value
                }
            }
        }

        let resolvedTeam: String
        if !teamIdentifier.isEmpty {
            resolvedTeam = teamIdentifier
        } else if let profileTeam = profile?.teamID, !profileTeam.isEmpty {
            resolvedTeam = profileTeam
        } else if let entTeam = merged["com.apple.developer.team-identifier"] as? String {
            resolvedTeam = entTeam
        } else {
            resolvedTeam = ""
        }

        if !resolvedTeam.isEmpty {
            merged["com.apple.developer.team-identifier"] = resolvedTeam
            merged["application-identifier"] = "\(resolvedTeam).\(bundleIdentifier)"
            if let rawKAG = merged["keychain-access-groups"] as? [String] {
                merged["keychain-access-groups"] = rawKAG.map { group in
                    if group.hasSuffix(".*") {
                        return "\(resolvedTeam).\(bundleIdentifier)"
                    }
                    return group
                }
            }
        }
        if merged["get-task-allow"] == nil {
            merged["get-task-allow"] = true
        }
        return merged
    }

    static func profileUsesExplicitAppID(_ profile: ProvisioningProfileDocument?) -> Bool {
        guard let appID = profile?.entitlements["application-identifier"] as? String,
              !appID.isEmpty else {
            return false
        }
        return !appID.hasSuffix(".*") && appID != "*"
    }

    // MARK: - Private Helpers

    private static func isUnderNestedContainer(_ relPath: String) -> Bool {
        if relPath.hasPrefix("Library/Automator/")
            || relPath.hasPrefix("Library/Spotlight/")
            || relPath.hasPrefix("Library/LoginItems/") {
            return true
        }
        guard let slashIdx = relPath.firstIndex(of: "/") else {
            return false
        }
        let firstComponent = String(relPath[..<slashIdx])
        return nestedContainers.contains(firstComponent)
    }

    private static func isOptionalLocalizationPath(_ relPath: String) -> Bool {
        if relPath.hasPrefix("Base.lproj/") {
            return false
        }
        let parts = relPath.split(separator: "/")
        return parts.dropLast().contains { $0.hasSuffix(".lproj") }
    }
}
