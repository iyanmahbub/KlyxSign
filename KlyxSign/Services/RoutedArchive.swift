import Foundation

/// Inspect code in an extracted private workspace. SayoCore can sign frameworks
/// inside-out; it cannot accept a profile map for extension and Watch targets.
/// Fail before touching any such bundle instead of silently removing it.
struct RoutedArchive {
    let app: URL
    let plan: InstallPlan
    let frameworks: Set<String>

    init(extracted: URL) throws {
        let root = try SmartInstallRouter.rootApp(in: extracted)
        let plan = try SmartInstallRouter.inspect(appBundle: root)
        try Self.checkExecutable(in: root)
        guard !plan.hasExtensions else { throw Self.nestedProfileError() }
        for name in ["Watch", "PlugIns", "Extensions", "AppClips", "SC_Info"]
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
            switch item.pathExtension.lowercased() {
            case "app", "appex", "xpc", "xctest": throw Self.nestedProfileError()
            case "framework":
                try Self.checkExecutable(in: item)
                frameworks.insert(String(item.path.dropFirst(root.path.count + 1)))
            default: break
            }
        }
        if let enumerationError { throw enumerationError }
        self.app = root
        self.plan = plan
        self.frameworks = frameworks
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
        // Encryption/load-command checks belong to macho_sign; don't call the
        // library UI's best-effort recursive fat-header preview on untrusted input.
    }

    /// Re-open the packed output, not the mutable sign directory. A structural
    /// check distinct from macOS codesign verification and the OS install verdict.
    func checkOutput(against input: RoutedArchive, id: String, profile: Data) throws -> IPAMetadataSummary {
        guard plan.bundleID == id, frameworks == input.frameworks,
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
