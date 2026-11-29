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
import KlyxShared

struct InstallPlan {
    enum Mode {
        /// Run inside KlyxSign's process (KlyxSandbox/Container).
        case container
        /// Sign and install to the system (SpringBoard).
        case springboard
    }

    var mode: Mode
    var bundleID: String
    var displayName: String
    /// CFBundleShortVersionString, for the signed-library record created at install.
    var version: String = ""
    /// Human-readable reasons SpringBoard mode was chosen; empty for container mode.
    var reasons: [String]
    var hasPush: Bool
    var hasExtensions: Bool
    /// What the embedded provisioning profile says, when the bundle carries one:
    /// an expired profile is worth telling the user *before* signing, not after.
    var provisioningNote: String?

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
    /// Explicit preferences are applied after capability analysis so the sheet can
    /// still explain what will be unavailable on a forced route.
    static func plan(for ipa: URL,
                     preference: InstallRoutePreference = .smartRoute) throws -> (plan: InstallPlan, input: ReviewedIPA) {
        let work = KlyxPaths.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let tree = work.appendingPathComponent("review", isDirectory: true)
        let receipt = try ArchiveSnapshot.extract(ipa, into: tree)
        var plan = try inspect(appBundle: rootApp(in: tree))
        switch preference {
        case .smartRoute:
            break
        case .homeScreen:
            plan.mode = .springboard
            if plan.reasons.isEmpty {
                plan.reasons = ["Home Screen was selected as the default route in KlyxSign Settings."]
            }
        case .guestRuntime:
            plan.mode = .container
            if !plan.reasons.isEmpty {
                plan.reasons.insert(
                    "Guest Runtime was selected; SpringBoard-only capabilities may not work inside a guest.",
                    at: 0
                )
            }
        }
        return (plan, receipt)
    }

    static func rootApp(in extracted: URL) throws -> URL {
        let payload = extracted.appendingPathComponent("Payload", isDirectory: true)
        let apps = try FileManager.default.contentsOfDirectory(at: payload, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let app = apps.first, try app.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw SayoError("Expected exactly one application directory in Payload.")
        }
        return app
    }

    /// Inspects an already-unpacked .app.
    static func inspect(appBundle: URL) throws -> InstallPlan {
        let plistURL = appBundle.appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw SayoError("The app bundle has no readable Info.plist.")
        }

        guard let bundleID = plist["CFBundleIdentifier"] as? String, !bundleID.isEmpty else {
            throw SayoError("The app bundle has no identifier.")
        }
        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? bundleID
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? "0"

        // --- Inputs the decision needs ---------------------------------------
        // Push capability: UIBackgroundModes containing "remote-notification" is the
        // only Info.plist-declared requirement for APNs; the aps-environment
        // entitlement lives in the profile, not the app.
        let backgroundModes = plist["UIBackgroundModes"] as? [String] ?? []

        // Extensions: a host app carries .appex bundles in PlugIns/ or Extensions/.
        let ext = plist["NSExtension"] as? [String: Any]
        let isExtensionItself = ext?["NSExtensionPointIdentifier"] != nil

        var extensionBundles: [String] = []
        for folder in ["PlugIns", "Extensions"] {
            let dir = appBundle.appendingPathComponent(folder, isDirectory: true)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir,
                                                                     includingPropertiesForKeys: nil)) ?? []
            extensionBundles += items.filter { $0.pathExtension == "appex" }.map(\.lastPathComponent)
        }

        let decision = decide(backgroundModes: backgroundModes,
                              extensionBundleNames: extensionBundles,
                              isExtensionItself: isExtensionItself)

        // Facts and display text are computed separately: `reasons` is prose, these are
        // what the UI and the tests assert on. Deriving a boolean from the reason string
        // would make a copy-edit change the app's behaviour.
        return InstallPlan(mode: decision.mode,
                           bundleID: bundleID,
                           displayName: displayName,
                           version: version,
                           reasons: decision.reasons,
                           hasPush: hasPush(in: backgroundModes),
                           hasExtensions: isExtensionItself || !extensionBundles.isEmpty,
                           provisioningNote: provisioningNote(in: appBundle))
    }

    /// Reads the bundle's embedded profile through the lens. Kept off `reasons`:
    /// reasons answer "why SpringBoard", this answers "what will I be signing with",
    /// and a container-mode app deserves the warning too.
    static func provisioningNote(in appBundle: URL) -> String? {
        let profile = appBundle.appendingPathComponent("embedded.mobileprovision")
        guard let blob = try? Data(contentsOf: profile),
              let summary = ProfileLensService().summary(fromProvisioning: blob) else {
            return nil
        }
        if summary.isExpired() {
            return "The embedded provisioning profile \"\(summary.name)\" has expired."
        }
        if let expires = summary.expiresAt {
            let when = expires.formatted(date: .abbreviated, time: .omitted)
            return "Input contains profile \"\(summary.name)\" (\(summary.teamName)), valid until \(when)."
        }
        return "Input contains profile \"\(summary.name)\" (\(summary.teamName))."
    }

    /// Reason string used when push forced SpringBoard. Kept as a constant because the
    /// split between "why" and "what was detected" matters to callers: `reasons` is
    /// display text, the two booleans are facts.
    static let pushReason = "uses push notifications"

    /// The routing decision, with no I/O and no plist parsing.
    ///
    /// This is the whole policy: container mode is the default because it needs no
    /// per-install provisioning and outlives a free profile, and SpringBoard mode is
    /// forced exactly when the app depends on services keyed to an *installed* bundle
    /// identity (APNs registration, extension discovery). Extracted from `inspect`
    /// so it can be tested without building an IPA on disk.
    ///
    /// - Parameters:
    ///   - backgroundModes: the app's `UIBackgroundModes` array, verbatim.
    ///   - extensionBundleNames: `.appex` bundle names found in `PlugIns/`/`Extensions/`.
    ///   - isExtensionItself: true when the bundle *is* an extension (has `NSExtension`).
    static func decide(backgroundModes: [String],
                       extensionBundleNames: [String],
                       isExtensionItself: Bool) -> (mode: InstallPlan.Mode, reasons: [String]) {
        let usesPush = hasPush(in: backgroundModes)
        let hasExtensions = isExtensionItself || !extensionBundleNames.isEmpty

        var reasons: [String] = []
        if usesPush { reasons.append(pushReason) }
        if !extensionBundleNames.isEmpty {
            reasons.append("ships app extensions (\(extensionBundleNames.count))")
        }
        if isExtensionItself { reasons.append("is itself an app extension") }

        return ((usesPush || hasExtensions) ? .springboard : .container, reasons)
    }

    /// Whether the app declares APNs. Case-insensitive on purpose: `UIBackgroundModes`
    /// is documented as lowercase, but an IPA's plist is untrusted input and a
    /// capitalised value must not silently downgrade a push app into container mode.
    static func hasPush(in backgroundModes: [String]) -> Bool {
        backgroundModes.contains { $0.lowercased() == "remote-notification" }
    }
}
