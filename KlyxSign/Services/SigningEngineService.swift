import Foundation
import KlyxShared

/// The confirmed IPA route uses the same identity, profile and signing-engine
/// contract as the signer UI, not the legacy defaults contract.
@MainActor
final class SigningEngineService: SigningEnginePort, ObservableObject {
    @Published private(set) var state: SigningState = .idle
    var onProgress: ((Double) -> Void)?
    private let profiles = SelectedSigningProfile()
    private let keptOriginals: KeptOriginalsStore?
    private var active: UUID?

    init(keptOriginals: KeptOriginalsStore? = nil) {
        self.keptOriginals = keptOriginals
    }

    var selectedID: UUID? { profiles.selected?.id }
    var isReady: Bool { selectedID != nil }
    var readinessNote: String {
        guard let cert = profiles.selected else { return "Select a current identity and profile in Certificates." }
        return "Selected: \(cert.nickname) (\(cert.profile.name)). The signing key and device profile are checked before signing."
    }

    func sign(_ request: ArchiveSignRequest) async throws -> SignedIPAArtifact {
        guard active == nil else { throw KlyxSignError("Another signing job is already running.") }
        let job = UUID()
        active = job
        defer { active = nil }
        state = .running(progress: 0)
        do {
            guard selectedID == request.certificateID else { throw KlyxSignError("The identity selection changed. Check Certificates and try again.") }
            let artifact = try await stage(request, job: job)
            state = .finished(output: artifact.url)
            return artifact
        } catch {
            let surfaced = SigningFailureDetails.wrapping(
                error,
                path: request.input.url.path,
                bundleID: request.expectedBundleID
            )
            state = .failed(reason: surfaced.localizedDescription)
            throw surfaced
        }
    }

    private func stage(_ request: ArchiveSignRequest, job: UUID) async throws -> SignedIPAArtifact {
        let fm = FileManager.default
        let work = KlyxPaths.work.appendingPathComponent(job.uuidString, isDirectory: true)
        let staged = work.appendingPathComponent("output.ipa")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let (prepared, root, plan) = try await Task.detached(priority: .userInitiated) {
            let copy = try WorkingCopyStripper.prepareWorkingCopy(
                from: request.input.url,
                into: work,
                overrides: request.overrides,
                expectedSHA256: request.input.sha256
            )
            let (root, plan) = try RoutedArchive.inspectRoot(in: copy.tree)
            return (copy, root, plan)
        }.value
        try Task.checkCancellation()
        guard plan.bundleID == request.expectedBundleID else { throw KlyxSignError("The IPA changed after inspection. Import it again.") }
        let declaredAppGroups = IPAPreflightService.declaredAppGroups(in: root)
        let context = try await profiles.resolve(
            request: request,
            app: plan,
            declaredAppGroups: declaredAppGroups
        )
        try Task.checkCancellation()

        let profileDocument = try IdentityParser.parseMobileProvision(context.profile)
        let profileApplicationIdentifier = profileDocument.entitlements["application-identifier"] as? String ?? ""
        let supportsWildcardNestedExtensions = profileApplicationIdentifier.hasSuffix(".*")
            && !request.overrides.stripAppExtensions
        let workingTree = prepared.tree
        let targetRootBundleID = context.bundleID
        let signingTeamID = context.identity.teamID
        let input = try await Task.detached(priority: .userInitiated) {
            if supportsWildcardNestedExtensions {
                try WorkingCopyStripper.rewriteNestedBundleIdentifiers(
                    in: root,
                    rootBundleID: targetRootBundleID,
                    teamID: signingTeamID,
                    profileApplicationIdentifier: profileApplicationIdentifier
                )
            }
            return try RoutedArchive(
                extracted: workingTree,
                allowNestedExtensions: supportsWildcardNestedExtensions
            )
        }.value
        try Task.checkCancellation()
        let notify: (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                guard let self, self.active == job else { return }
                self.state = .running(progress: fraction)
                self.onProgress?(fraction)
            }
        }
        let execContext = SigningExecutionContext(
            request: request,
            prepared: prepared,
            input: input,
            context: context,
            work: work,
            staged: staged,
            notify: notify
        )
        let metadata = try await Self.executeSigningWork(execContext)
        try Task.checkCancellation()
        let url = KlyxPaths.signed.appendingPathComponent(job.uuidString + ".ipa")
        try fm.moveItem(at: staged, to: url)

        let cachedOriginal = keptOriginals?.storeOriginalIfEnabled(
            from: request.input.url,
            bundleID: input.plan.bundleID,
            displayName: metadata.displayName,
            version: metadata.version
        )
        let sha256Hex = cachedOriginal?.sha256Hex ?? KeptOriginalsStore.hexString(from: request.input.sha256)

        return SignedIPAArtifact(
            url: url,
            metadata: metadata,
            certificateID: context.certificate.id,
            certificateName: context.certificate.nickname,
            viaAppleID: context.certificate.fromAppleID,
            localProvision: context.localProvision,
            validUntil: context.validUntil,
            originalSHA256Hex: sha256Hex,
            originalBundleID: input.plan.bundleID,
            overrides: request.overrides,
            appliedTweaks: request.injectedTweaks.map(\.lastPathComponent)
        )
    }

    nonisolated private static func executeSigningWork(_ exec: SigningExecutionContext) async throws -> IPAMetadataSummary {
        let request = exec.request
        let prepared = exec.prepared
        let input = exec.input
        let context = exec.context
        let work = exec.work
        let staged = exec.staged
        let notify = exec.notify
        let entitlementsOverride = prepared.stripResult.overrideEntitlementsURL
        let tweakURLs = request.injectedTweaks
        let targetContainer = request.targetContainer

        return try await Task.detached(priority: .userInitiated) {
            if targetContainer {
                let infoData = try Data(contentsOf: input.app.appendingPathComponent("Info.plist"))
                guard let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
                      let exeName = info["CFBundleExecutable"] as? String else {
                    throw KlyxSignError("Cannot read the target app executable metadata.")
                }
                let binaryURL = input.app.appendingPathComponent(exeName)
                let status = klyx_macho_patch_file_to_dylib(binaryURL.path)
                guard status == KLYX_MACHO_OK else {
                    let reason = String(cString: klyx_macho_status_string(status))
                    let bundleID = info["CFBundleIdentifier"] as? String ?? context.bundleID
                    throw SigningFailureDetails(
                        path: binaryURL.path,
                        bundleID: bundleID,
                        detail: "Core/KlyxMachO returned code \(status) (\(reason)) while preparing the target-container executable."
                    )
                }
            }

            let initialFrameworks = Set(input.frameworks)
            let options = KlyxBundleSignOptions(
                bundleIDOverride: context.bundleID,
                overrideEntitlementsURL: entitlementsOverride,
                tweakURLs: tweakURLs,
                compressionLevel: context.compression,
                progressHandler: { fraction, _ in notify(fraction) }
            )

            try CodeSignerService.signAppBundle(
                at: input.app,
                profileData: context.profile,
                identity: context.identity,
                options: options
            )

            var additionalFrameworks = Set<String>()
            let fwDir = input.app.appendingPathComponent("Frameworks", isDirectory: true)
            if let fwEntries = try? FileManager.default.contentsOfDirectory(
                at: fwDir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) {
                for entry in fwEntries where entry.pathExtension.lowercased() == "framework" {
                    let rel = "Frameworks/\(entry.lastPathComponent)"
                    if !initialFrameworks.contains(rel) {
                        additionalFrameworks.insert(rel)
                    }
                }
            }

            try ArchiveExtractor.createZip(
                from: prepared.tree,
                to: staged,
                compressionLevel: context.compression
            )
            let check = work.appendingPathComponent("check", isDirectory: true)
            try ArchiveExtractor.extractZip(at: staged, to: check)
            return try RoutedArchive(
                extracted: check,
                allowNestedExtensions: input.allowsNestedExtensions
            ).checkOutput(
                against: input,
                id: context.bundleID,
                profile: context.profile,
                additionalFrameworks: additionalFrameworks
            )
        }.value
    }
}

private struct SigningExecutionContext {
    let request: ArchiveSignRequest
    let prepared: PreparedWorkingCopy
    let input: RoutedArchive
    let context: ArchiveSigningContext
    let work: URL
    let staged: URL
    let notify: (Double) -> Void
}
