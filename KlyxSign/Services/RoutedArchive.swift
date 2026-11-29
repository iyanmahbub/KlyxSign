import Foundation
import KlyxShared

/// Inspect code in an extracted private workspace. SayoCore can sign frameworks
/// inside-out; it cannot accept a profile map for extension and Watch targets.
/// Throw structured `SigningRecoveryError` values for strippable targets instead
/// of silently removing them.
struct RoutedArchive {
    let app: URL
    let plan: InstallPlan
    let frameworks: Set<String>
    let declaredAppGroups: [String]

    init(extracted: URL) throws {
        let root = try SmartInstallRouter.rootApp(in: extracted)
        let plan = try SmartInstallRouter.inspect(appBundle: root)
        try Self.checkExecutable(in: root)

        let embeddedExtensions = Self.listExtensions(in: root)
        if !embeddedExtensions.isEmpty {
            throw SigningRecoveryError.unsupportedAppExtensions(embeddedExtensions)
        }
        if plan.hasExtensions {
            throw SigningRecoveryError.unsupportedAppExtensions([root.lastPathComponent])
        }

        let watchDir = root.appendingPathComponent("Watch", isDirectory: true)
        if FileManager.default.fileExists(atPath: watchDir.path) {
            let watchApps = Self.listWatchApps(in: root)
            throw SigningRecoveryError.unsupportedWatchApps(watchApps.isEmpty ? ["Watch"] : watchApps)
        }

        for name in ["PlugIns", "Extensions", "AppClips", "SC_Info"]
        where FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
            throw SayoError("The routed signer does not support \(name). No components have been removed.")
        }

        var frameworks = Set<String>()
        var enumerationError: Error?
        guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, errorHandler: { _, error in
            enumerationError = error
            return false
        }) else { throw SayoError("Cannot enumerate the application bundle.") }
        for case let item as URL in entries {
            let relative = String(item.path.dropFirst(root.path.count + 1))
            switch item.pathExtension.lowercased() {
            case "appex":
                throw SigningRecoveryError.unsupportedAppExtensions([relative])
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
        self.declaredAppGroups = IPAPreflightService.declaredAppGroups(in: root)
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

    private static func nestedProfileError() -> SayoError {
        SayoError("This IPA has nested app or extension code. Per-bundle profiles are not supported by the routed signer.")
    }

    private static func checkExecutable(in bundle: URL) throws {
        let plist = try Data(contentsOf: bundle.appendingPathComponent("Info.plist"))
        guard let info = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let exe = info["CFBundleExecutable"] as? String, !exe.isEmpty, exe != ".", exe != "..",
              !exe.contains("/"), !exe.contains("\\"), !exe.contains("\0"), exe.utf8.count < 256 else {
            throw SayoError("Missing or invalid executable name in \(bundle.lastPathComponent).")
        }
        let binary = bundle.appendingPathComponent(exe)
        guard try binary.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw SayoError("Expected an executable file in \(bundle.lastPathComponent).")
        }
        if let inspected = try? MachOInspector.inspect(url: binary), inspected.isEncrypted {
            throw SigningRecoveryError.encryptedBinary(executableName: exe, cryptIDs: inspected.cryptIDs)
        }
    }

    /// Re-open the packed output, not the mutable sign directory. A structural
    /// check distinct from macOS codesign verification and the OS install verdict.
    func checkOutput(against input: RoutedArchive,
                     id: String,
                     profile: Data,
                     additionalFrameworks: Set<String> = []) throws -> IPAMetadataSummary {
        let expectedFrameworks = input.frameworks.union(additionalFrameworks)
        guard plan.bundleID == id, frameworks == expectedFrameworks,
              try Data(contentsOf: app.appendingPathComponent("embedded.mobileprovision")) == profile else {
            throw SayoError("The signed IPA does not match the selected profile, identifier or framework inventory.")
        }
        for path in frameworks.union([""]) {
            let seal = app.appendingPathComponent(path).appendingPathComponent("_CodeSignature/CodeResources")
            let data = try Data(contentsOf: seal)
            guard try PropertyListSerialization.propertyList(from: data, format: nil) is [String: Any] else {
                throw SayoError("Unreadable resource seal in the signed IPA.")
            }
        }
        let info = try Data(contentsOf: app.appendingPathComponent("Info.plist"))
        guard let metadata = ProfileLensService().summary(fromInfoPlist: info) else { throw SayoError("Unreadable signed metadata.") }
        return metadata
    }
}
