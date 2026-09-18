import Foundation
import KlyxShared

/// Inspect code in an extracted private workspace. The signing engine can sign frameworks
/// and eligible wildcard-profile `.appex` targets inside-out, but this route does
/// not accept per-bundle profile maps and never signs Watch apps. Throw structured
/// `SigningRecoveryError` values for strippable targets instead of silently removing them.
struct RoutedArchive {
    let app: URL
    let plan: InstallPlan
    let frameworks: Set<String>
    let nestedExtensions: Set<String>
    let nestedExtensionBundleIDs: [String: String]
    let allowsNestedExtensions: Bool
    let declaredAppGroups: [String]

    init(extracted: URL, allowNestedExtensions: Bool = false) throws {
        let (root, plan) = try Self.inspectRoot(in: extracted)
        let embeddedExtensions = Self.listExtensions(in: root)
        if !embeddedExtensions.isEmpty && !allowNestedExtensions {
            throw SigningRecoveryError.unsupportedAppExtensions(embeddedExtensions)
        }
        if plan.hasExtensions && embeddedExtensions.isEmpty {
            throw SigningRecoveryError.unsupportedAppExtensions([root.lastPathComponent])
        }

        let watchDir = root.appendingPathComponent("Watch", isDirectory: true)
        if FileManager.default.fileExists(atPath: watchDir.path) {
            let watchApps = Self.listWatchApps(in: root)
            throw SigningRecoveryError.unsupportedWatchApps(watchApps.isEmpty ? ["Watch"] : watchApps)
        }

        for name in ["PlugIns", "Extensions", "AppClips", "SC_Info"]
        where FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
            if allowNestedExtensions && ["PlugIns", "Extensions"].contains(name) { continue }
            throw KlyxSignError("The routed signer does not support \(name). No components have been removed.")
        }

        var frameworks = Set<String>()
        var nestedExtensions = Set<String>()
        var nestedExtensionBundleIDs: [String: String] = [:]
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
            enumerationError = error
            return false
        }) else { throw KlyxSignError("Cannot enumerate the application bundle.") }
        for case let item as URL in entries {
            let relative = String(item.path.dropFirst(root.path.count + 1))
            switch item.pathExtension.lowercased() {
            case "appex":
                guard allowNestedExtensions else {
                    throw SigningRecoveryError.unsupportedAppExtensions([relative])
                }
                let pathComponents = relative.split(separator: "/")
                guard pathComponents.count == 2,
                      ["PlugIns", "Extensions"].contains(String(pathComponents[0])) else {
                    throw Self.nestedProfileError()
                }
                nestedExtensionBundleIDs[relative] = try Self.checkExecutable(in: item)
                nestedExtensions.insert(relative)
            case "app":
                if relative.hasPrefix("Watch/") {
                    throw SigningRecoveryError.unsupportedWatchApps([relative])
                }
                throw Self.nestedProfileError()
            case "xpc", "xctest":
                throw Self.nestedProfileError()
            case "framework":
                try Self.checkExecutable(in: item)
                frameworks.insert(relative)
            default: break
            }
        }
        if let enumerationError { throw enumerationError }
        self.app = root
        self.plan = plan
        self.frameworks = frameworks
        self.nestedExtensions = nestedExtensions
        self.nestedExtensionBundleIDs = nestedExtensionBundleIDs
        self.allowsNestedExtensions = allowNestedExtensions
        self.declaredAppGroups = IPAPreflightService.declaredAppGroups(in: root)
    }

    static func inspectRoot(in extracted: URL) throws -> (app: URL, plan: InstallPlan) {
        let root = try SmartInstallRouter.rootApp(in: extracted)
        let plan = try SmartInstallRouter.inspect(appBundle: root)
        try checkExecutable(in: root)
        return (root, plan)
    }

    private static func expectedNestedBundleID(_ bundleID: String,
                                               oldRootID: String,
                                               newRootID: String) -> String {
        guard oldRootID != newRootID else { return bundleID }
        let targetIsNestedUnderSource = newRootID.hasPrefix(oldRootID + ".")
        if targetIsNestedUnderSource,
           bundleID == newRootID || bundleID.hasPrefix(newRootID + ".") {
            return bundleID
        }
        if bundleID == oldRootID { return newRootID }
        guard bundleID.hasPrefix(oldRootID + ".") else { return bundleID }
        return newRootID + String(bundleID.dropFirst(oldRootID.count))
    }

    private static func listExtensions(in root: URL) -> [String] {
        var found: [String] = []
        for folder in ["PlugIns", "Extensions"] {
            let dir = root.appendingPathComponent(folder, isDirectory: true)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension.lowercased() == "appex" {
                found.append("\(folder)/\(item.lastPathComponent)")
            }
        }
        return found.sorted()
    }

    private static func listWatchApps(in root: URL) -> [String] {
        let dir = root.appendingPathComponent("Watch", isDirectory: true)
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { $0.pathExtension.lowercased() == "app" }
            .map { "Watch/\($0.lastPathComponent)" }
            .sorted()
    }

    private static func nestedProfileError() -> KlyxSignError {
        KlyxSignError("This IPA has nested app or extension code. Per-bundle profiles are not supported by the routed signer.")
    }

    @discardableResult
    private static func checkExecutable(in bundle: URL) throws -> String {
        let plist = try Data(contentsOf: bundle.appendingPathComponent("Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty, exe != ".", exe != "..",
              !exe.contains("/"), !exe.contains("\\"), !exe.contains("\0"), exe.utf8.count < 256 else {
            throw KlyxSignError("Missing or invalid executable name in \(bundle.lastPathComponent).")
        }
        let binary = bundle.appendingPathComponent(exe)
        guard try binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw KlyxSignError("Expected an executable file in \(bundle.lastPathComponent).")
        }
        let bundleID = info["CFBundleIdentifier"] as? String ?? bundle.lastPathComponent
        let inspected: MachOInspectionResult
        do {
            inspected = try MachOInspector.inspect(url: binary)
        } catch {
            throw SigningFailureDetails(
                path: binary.path,
                bundleID: bundleID,
                detail: "Could not inspect the Mach-O executable: \(error.localizedDescription)"
            )
        }
        guard !inspected.architectures.isEmpty else {
            throw SigningFailureDetails(
                path: binary.path,
                bundleID: bundleID,
                detail: "The executable is not a readable Mach-O binary."
            )
        }
        if inspected.isEncrypted {
            throw SigningRecoveryError.encryptedBinaryWithDetails(
                path: binary.path,
                bundleID: bundleID,
                executableName: exe,
                cryptIDs: inspected.cryptIDs
            )
        }
        return bundleID
    }

    /// Re-open the packed output, not the mutable sign directory. A structural
    /// check distinct from macOS codesign verification and the OS install verdict.
    func checkOutput(against input: RoutedArchive,
                     id: String,
                     profile: Data,
                     additionalFrameworks: Set<String> = []) throws -> IPAMetadataSummary {
        let expectedFrameworks = input.frameworks.union(additionalFrameworks)
        guard plan.bundleID == id, frameworks == expectedFrameworks,
              nestedExtensions == input.nestedExtensions,
              Set(nestedExtensionBundleIDs.keys) == nestedExtensions,
              try Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")) == profile else {
            throw KlyxSignError("The signed IPA does not match the selected profile, identifier or nested-code inventory.")
        }
        for (path, originalID) in input.nestedExtensionBundleIDs {
            let infoURL = app.appendingPathComponent(path).appendingPathComponent("Info.plist")
            let infoData = try Data(contentsOf: infoURL)
            guard let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
                  let actualID = info["CFBundleIdentifier"] as? String,
                  actualID == Self.expectedNestedBundleID(
                    originalID,
                    oldRootID: input.plan.bundleID,
                    newRootID: id
                  ) else {
                throw KlyxSignError("Nested extension \(path) has an unexpected bundle identifier in the signed IPA.")
            }
        }
        for path in frameworks.union(nestedExtensions).union([""]) {
            let seal = app.appendingPathComponent(path).appendingPathComponent("_CodeSignature/CodeResources")
            let data = try Data(contentsOf: seal)
            guard try PropertyListSerialization.propertyList(from: data, format: nil) is [String: Any] else {
                throw KlyxSignError("Unreadable resource seal in the signed IPA at \(path.isEmpty ? "the app root" : path).")
            }
        }
        for path in nestedExtensions {
            let nestedProfileURL = app.appendingPathComponent(path).appendingPathComponent("embedded.mobileprovision")
            guard try Data(contentsOf: nestedProfileURL) == profile else {
                throw KlyxSignError("Nested extension \(path) does not contain the selected provisioning profile.")
            }
        }
        let info = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        guard let metadata = ProfileLensService().summary(fromInfoPlist: info) else { throw KlyxSignError("Unreadable signed metadata.") }
        return metadata
    }
}
