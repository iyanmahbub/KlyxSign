//
//  SmartInstallRouter.swift
//  KlyxSign
//
//  Decides, for every incoming IPA, whether it should run inside KlyxSign's own
//  process (Container mode, via KlyxSandbox / SayoSign's Container) or be installed
//  to SpringBoard (SpringBoard mode).
//
//  THE RULE, AND WHY
//  -----------------
//  Container mode is the default because it needs no per-install provisioning and
//  keeps the app alive past a free-profile's limits. It cannot be used when the app
//  depends on system services that are keyed to the *installed* bundle identity:
//
//    * Push notifications  - APNs registration is bound to an installed bundle id +
//                            provisioning profile. A container-hosted app cannot
//                            obtain a device token, so the feature would silently fail.
//    * Widgets / extensions - WidgetKit, Share, and Intent extensions are discovered
//                            by the system from an installed bundle. Inside a
//                            container they are never registered.
//
//  So: container by default, SpringBoard when either is detected. The detection reads
//  the IPA's real bundle layout rather than guessing from the bundle id.
//
//  IMPORTANT LIMITATION (verified, not assumed)
//  --------------------------------------------
//  The vendored signer takes a directory of extracted files, not a zip:
//    `sayo_sign_app(app_dir, …)` in Engines/KlyxCoreC/include/sayo.h
//  and `sayo_sign_ipa(…)` exists but is not surfaced by the vendored Swift layer.
//  See Engines/KlyxCoreC/src/zip.c for the ZIP64 reader. Inspection here therefore
//  unzips to scratch space with `SayoCore.unzip` (a real, existing API at
//  Engines/KlyxSignerUI/Sources/Core.swift) and inspects the extracted tree, which is
//  exactly the artifact the signer consumes. No zip is read by hand.
//

import Foundation

struct InstallPlan {
    enum Mode {
        /// Run inside KlyxSign's process (KlyxSandbox/Container).
        case container
        /// Sign and install to the system (SpringBoard).
        case springboard
    }

    var mode: Mode
    var appBundle: URL
    var bundleID: String
    var displayName: String
    /// Human-readable reasons SpringBoard mode was chosen; empty for container mode.
    var reasons: [String]
    var hasPush: Bool
    var hasExtensions: Bool

    var summary: String {
        switch mode {
        case .container:
            return "Runs inside KlyxSign. No install, no profile expiry."
        case .springboard:
            return "Installs to the home screen: " + reasons.joined(separator: ", ")
        }
    }
}

enum SmartInstallRouter {
    /// Analyses an IPA without side effects other than the scratch directory.
    static func plan(for ipa: URL) throws -> InstallPlan {
        let work = KlyxPaths.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        try SayoCore.unzip(ipa, to: work)

        let payload = work.appendingPathComponent("Payload", isDirectory: true)
        guard let appBundle = (try? FileManager.default.contentsOfDirectory(at: payload,
                                                                          includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension == "app" }) else {
            throw SayoError("The IPA has no Payload/*.app inside it.")
        }

        return try inspect(appBundle: appBundle)
    }

    /// Inspects an already-unpacked .app.
    static func inspect(appBundle: URL) throws -> InstallPlan {
        let plistURL = appBundle.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw SayoError("The app bundle has no readable Info.plist.")
        }

        let bundleID = plist["CFBundleIdentifier"] as? String ?? "unknown"
        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? bundleID

        // --- Push capability -------------------------------------------------
        // UIBackgroundModes containing "remote-notification" is the only
        // Info.plist-declared requirement for APNs; the aps-environment
        // entitlement lives in the profile, not the app.
        let backgroundModes = plist["UIBackgroundModes"] as? [String] ?? []
        let hasPush = backgroundModes.contains("remote-notification")

        // --- Extensions ------------------------------------------------------
        let ext = plist["NSExtension"] as? [String: Any]
        let extPoint = ext?["NSExtensionPointIdentifier"] as? String
        let isExtensionItself = extPoint != nil

        // A host app carries .appex bundles in PlugIns/ or Extensions/.
        var extensionBundles: [String] = []
        for folder in ["PlugIns", "Extensions"] {
            let dir = appBundle.appendingPathComponent(folder, isDirectory: true)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            extensionBundles += items.filter { $0.pathExtension == "appex" }.map(\.lastPathComponent)
        }
        let hasExtensions = isExtensionItself || !extensionBundles.isEmpty

        var reasons: [String] = []
        if hasPush { reasons.append("uses push notifications") }
        if !extensionBundles.isEmpty { reasons.append("ships app extensions (\(extensionBundles.count))") }
        if isExtensionItself { reasons.append("is itself an app extension") }

        let mode: InstallPlan.Mode = (hasPush || hasExtensions) ? .springboard : .container

        return InstallPlan(mode: mode,
                           appBundle: appBundle,
                           bundleID: bundleID,
                           displayName: displayName,
                           reasons: reasons,
                           hasPush: hasPush,
                           hasExtensions: hasExtensions)
    }
}
