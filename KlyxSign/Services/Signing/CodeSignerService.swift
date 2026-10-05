//
//  CodeSignerService.swift
//  KlyxSign/Services/Signing
//
//  First-party Apple Mach-O & iOS bundle code-signing engine (`CodeDirectory`
//  v20400, 4096-byte page SHA-256 hashes, special slots -1/-2/-3/-5/-7,
//  detached RFC 5652 CMS `SignedData`, tweak `.dylib`/`.deb` injection, and
//  inside-out bundle signing `.dylib` -> `.framework` -> `.appex` -> `.app`).
//

import CryptoKit
import Foundation

struct KlyxBundleSignOptions: @unchecked Sendable {
    var bundleIDOverride: String?
    var displayNameOverride: String?
    var bundleVersionOverride: String?
    var overrideEntitlementsURL: URL?
    var tweakURLs: [URL] = []
    var removePlugIns: Bool = false
    var removeSupportedDevices: Bool = false
    var enableFileSharing: Bool = false
    var compressionLevel: Int32 = 6
    var progressHandler: (@Sendable (Double, String) -> Void)?
}

enum CodeSignerService {

    struct BundleSignContext {
        let profile: ProvisioningProfileDocument?
        let overrideEntitlements: [String: Any]?
        let teamID: String
        let identity: KlyxSigningIdentity
    }

    struct MachOSignInput {
        let identifier: String
        let teamID: String
        let isMainExecutable: Bool
        let infoPlistData: Data?
        let codeResourcesData: Data?
        let entitlements: [String: Any]?
        let identity: KlyxSigningIdentity
    }

    // MARK: - Top-Level IPA & App Bundle Signing

    static func signIPA(
        at inputIPAURL: URL,
        outputIPAURL: URL,
        profileData: Data?,
        identity: KlyxSigningIdentity,
        options: KlyxBundleSignOptions
    ) throws {
        let fm = FileManager.default
        let scratchRoot = fm.temporaryDirectory.appendingPathComponent(
            "klyx-sign-\(UUID().uuidString)",
            isDirectory: true
        )
        try fm.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: scratchRoot) }

        options.progressHandler?(0.08, "Extracting IPA archive")
        let appBundleURL = try ArchiveExtractor.extractIPA(at: inputIPAURL, to: scratchRoot)

        try signAppBundle(
            at: appBundleURL,
            profileData: profileData,
            identity: identity,
            options: options
        )

        options.progressHandler?(0.90, "Packaging signed IPA")
        try ArchiveExtractor.createZip(
            from: scratchRoot,
            to: outputIPAURL,
            compressionLevel: options.compressionLevel
        )
        options.progressHandler?(1.0, "Signing complete")
    }

    static func signAppBundle(
        at appBundleURL: URL,
        profileData: Data?,
        identity: KlyxSigningIdentity,
        options: KlyxBundleSignOptions
    ) throws {
        let profileDoc: ProvisioningProfileDocument?
        if let profileData, !profileData.isEmpty {
            profileDoc = try IdentityParser.parseMobileProvision(profileData)
        } else {
            profileDoc = nil
        }

        try pruneOrValidateNestedBundles(in: appBundleURL, profile: profileDoc, removePlugIns: options.removePlugIns)
        let executableName = try applyBundleInfoOverrides(in: appBundleURL, options: options)

        let mainBinaryURL = appBundleURL.appendingPathComponent(executableName)
        guard FileManager.default.fileExists(atPath: mainBinaryURL.path) else {
            throw KlyxSigningError.missingExecutable(executableName)
        }

        if !options.tweakURLs.isEmpty {
            options.progressHandler?(0.25, "Injecting tweak libraries")
            try stageAndInjectTweaks(
                tweakURLs: options.tweakURLs,
                appBundleURL: appBundleURL,
                mainBinaryURL: mainBinaryURL
            )
        }

        let context = BundleSignContext(
            profile: profileDoc,
            overrideEntitlements: options.overrideEntitlementsURL.flatMap(loadPropertyListDict(at:)),
            teamID: !identity.teamID.isEmpty ? identity.teamID : (profileDoc?.teamID ?? ""),
            identity: identity
        )
        options.progressHandler?(0.45, "Signing embedded frameworks and libraries")
        try signBundleRecursively(bundleURL: appBundleURL, isRootOrExtension: true, context: context)
        options.progressHandler?(0.85, "Finalized bundle code signature")
    }

    private static func pruneOrValidateNestedBundles(
        in appBundleURL: URL,
        profile: ProvisioningProfileDocument?,
        removePlugIns: Bool
    ) throws {
        let fm = FileManager.default
        let forbiddenNestedDirs = ["PlugIns", "Extensions", "Watch"]
        if removePlugIns {
            for dirName in forbiddenNestedDirs {
                let target = appBundleURL.appendingPathComponent(dirName, isDirectory: true)
                if fm.fileExists(atPath: target.path) {
                    try fm.removeItem(at: target)
                }
            }
        } else if BundleResourceSealer.profileUsesExplicitAppID(profile) {
            for dirName in forbiddenNestedDirs {
                var isDir: ObjCBool = false
                let target = appBundleURL.appendingPathComponent(dirName, isDirectory: true)
                if fm.fileExists(atPath: target.path, isDirectory: &isDir), isDir.boolValue {
                    throw KlyxSigningError.invalidProvisioningProfile(
                        "Explicit App ID profile cannot sign '\(dirName)' without stripping (no bundles removed)."
                    )
                }
            }
        }
    }

    private static func applyBundleInfoOverrides(
        in appBundleURL: URL,
        options: KlyxBundleSignOptions
    ) throws -> String {
        let rootInfoURL = appBundleURL.appendingPathComponent("Info.plist")
        guard var rootInfo = loadPropertyListDict(at: rootInfoURL),
              let originalBundleID = rootInfo["CFBundleIdentifier"] as? String,
              let executableName = rootInfo["CFBundleExecutable"] as? String,
              !executableName.isEmpty else {
            throw KlyxSigningError.missingBundleInfoPlist(appBundleURL.lastPathComponent)
        }

        let effectiveBundleID: String
        if let overrideID = options.bundleIDOverride, !overrideID.isEmpty {
            effectiveBundleID = overrideID
            rootInfo["CFBundleIdentifier"] = overrideID
        } else {
            effectiveBundleID = originalBundleID
        }
        if let displayName = options.displayNameOverride, !displayName.isEmpty {
            rootInfo["CFBundleDisplayName"] = displayName
            rootInfo["CFBundleName"] = displayName
        }
        if let version = options.bundleVersionOverride, !version.isEmpty {
            rootInfo["CFBundleShortVersionString"] = version
        }
        if options.removeSupportedDevices {
            rootInfo.removeValue(forKey: "UISupportedDevices")
        }
        if options.enableFileSharing {
            rootInfo["UIFileSharingEnabled"] = true
            rootInfo["LSSupportsOpeningDocumentsInPlace"] = true
        }
        if effectiveBundleID != originalBundleID
            || options.displayNameOverride != nil
            || options.bundleVersionOverride != nil
            || options.removeSupportedDevices
            || options.enableFileSharing {
            try savePropertyListDict(rootInfo, to: rootInfoURL)
        }

        if effectiveBundleID != originalBundleID {
            try remapNestedBundleIdentifiers(
                in: appBundleURL,
                oldRootID: originalBundleID,
                newRootID: effectiveBundleID
            )
        }
        return executableName
    }

    // MARK: - Recursive Inside-Out Bundle Signer

    @discardableResult
    private static func signBundleRecursively(
        bundleURL: URL,
        isRootOrExtension: Bool,
        context: BundleSignContext
    ) throws -> Data? {
        let infoURL = bundleURL.appendingPathComponent("Info.plist")
        guard let infoDict = loadPropertyListDict(at: infoURL),
              let execName = infoDict["CFBundleExecutable"] as? String,
              !execName.isEmpty else {
            return nil
        }

        let execURL = bundleURL.appendingPathComponent(execName)
        guard FileManager.default.fileExists(atPath: execURL.path) else {
            return nil
        }

        if isRootOrExtension, let profileData = context.profile?.rawData, !profileData.isEmpty {
            let embeddedURL = bundleURL.appendingPathComponent("embedded.mobileprovision")
            try profileData.write(to: embeddedURL, options: [.atomic])
        }

        let execData = try Data(contentsOf: execURL, options: [.mappedIfSafe])
        if execData.count >= 8 && execData.prefix(8) == Data("!<arch>\n".utf8) {
            return nil
        }

        let bundleID = (infoDict["CFBundleIdentifier"] as? String) ?? execName
        let directNestedSeals = try signNestedContainers(in: bundleURL, context: context)

        let resourcesXML = try BundleResourceSealer.writeCodeResources(
            for: bundleURL,
            executableName: execName,
            nestedSeals: directNestedSeals
        )
        let infoPlistBytes = try Data(contentsOf: infoURL)
        let entitlements: [String: Any]? = isRootOrExtension
            ? BundleResourceSealer.resolveEntitlements(
                profile: context.profile,
                overrideEntitlements: context.overrideEntitlements,
                bundleIdentifier: bundleID,
                teamIdentifier: context.teamID
            )
            : nil

        return try signMachOFile(
            at: execURL,
            input: MachOSignInput(
                identifier: bundleID,
                teamID: context.teamID,
                isMainExecutable: isRootOrExtension,
                infoPlistData: infoPlistBytes,
                codeResourcesData: resourcesXML,
                entitlements: entitlements,
                identity: context.identity
            )
        )
    }

    private static func signNestedContainers(
        in bundleURL: URL,
        context: BundleSignContext
    ) throws -> [NestedCodeSeal] {
        let fm = FileManager.default
        let childContainers = [
            "Frameworks", "SharedFrameworks", "PlugIns", "Extensions", "PlugInKit", "XPCServices", "Helpers", "Watch"
        ]
        var seals: [NestedCodeSeal] = []
        let frameworkContext = BundleSignContext(
            profile: context.profile,
            overrideEntitlements: nil,
            teamID: context.teamID,
            identity: context.identity
        )

        for containerName in childContainers {
            let containerURL = bundleURL.appendingPathComponent(containerName, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(
                at: containerURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for itemURL in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let ext = itemURL.pathExtension.lowercased()
                let relPath = "\(containerName)/\(itemURL.lastPathComponent)"
                if ext == "framework" {
                    if let cdHash = try signBundleRecursively(
                        bundleURL: itemURL,
                        isRootOrExtension: false,
                        context: frameworkContext
                    ), containerName != "Watch" {
                        seals.append(NestedCodeSeal(relativePath: relPath, cdHash20: cdHash))
                    }
                } else if ext == "appex" || ext == "app" || ext == "xpc" {
                    if let cdHash = try signBundleRecursively(
                        bundleURL: itemURL,
                        isRootOrExtension: true,
                        context: context
                    ), containerName != "Watch" {
                        seals.append(NestedCodeSeal(relativePath: relPath, cdHash20: cdHash))
                    }
                } else if ext == "dylib" {
                    let dylibID = itemURL.deletingPathExtension().lastPathComponent
                    let cdHash = try signMachOFile(
                        at: itemURL,
                        input: MachOSignInput(
                            identifier: dylibID,
                            teamID: context.teamID,
                            isMainExecutable: false,
                            infoPlistData: nil,
                            codeResourcesData: nil,
                            entitlements: nil,
                            identity: context.identity
                        )
                    )
                    if containerName != "Watch" {
                        seals.append(NestedCodeSeal(relativePath: relPath, cdHash20: cdHash))
                    }
                }
            }
        }
        return seals
    }
}
