import Foundation
import KlyxShared

/// The confirmed IPA route uses the same identity, profile and SayoCore API as
/// the signer UI, not the legacy ZSigner defaults contract used by LCUtils.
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
        guard active == nil else { throw SayoError("Another signing job is already running.") }
        let job = UUID()
        active = job
        defer { active = nil }
        state = .running(progress: 0)
        do {
            guard selectedID == request.certificateID else { throw SayoError("The identity selection changed. Check Certificates and try again.") }
            let artifact = try await stage(request, job: job)
            state = .finished(output: artifact.url)
            return artifact
        } catch {
            state = .failed(reason: error.localizedDescription)
            throw error
        }
    }

    private func stage(_ request: ArchiveSignRequest, job: UUID) async throws -> SignedIPAArtifact {
        let fm = FileManager.default
        let work = KlyxPaths.work.appendingPathComponent(job.uuidString, isDirectory: true)
        let staged = work.appendingPathComponent("output.ipa")
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let (prepared, input) = try await Task.detached(priority: .userInitiated) {
            let copy = try WorkingCopyStripper.prepareWorkingCopy(
                from: request.input.url,
                into: work,
                overrides: request.overrides,
                expectedSHA256: request.input.sha256
            )
            return (copy, try RoutedArchive(extracted: copy.tree))
        }.value
        try Task.checkCancellation()
        guard input.plan.bundleID == request.expectedBundleID else { throw SayoError("The IPA changed after inspection. Import it again.") }
        let context = try await profiles.resolve(
            request: request,
            app: input.plan,
            declaredAppGroups: input.declaredAppGroups
        )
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
        let hookCandidate = resolveHookFramework()

        return try await Task.detached(priority: .userInitiated) {
            var options = SayoCore.SignOptions()
            options.bundleID = context.bundleID
            options.compression = context.compression
            options.entitlements = entitlementsOverride
            options.container = targetContainer

            var additionalFrameworks = Set<String>()
            for tweak in tweakURLs {
                if tweak.pathExtension.lowercased() == "deb" {
                    let debDir = work.appendingPathComponent("deb-\(UUID().uuidString)", isDirectory: true)
                    options.injections += try SayoCore.extractDeb(tweak, to: debDir)
                } else {
                    options.injections.append(tweak)
                }
            }
            if !options.injections.isEmpty, let hook = hookCandidate {
                options.hookFramework = hook
                additionalFrameworks.insert("Frameworks/\(hook.lastPathComponent)")
            }
            if targetContainer {
                let infoData = try Data(contentsOf: input.app.appendingPathComponent("Info.plist"))
                guard let info = try PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
                      let exeName = info["CFBundleExecutable"] as? String,
                      sayo_macho_make_dylib(input.app.appendingPathComponent(exeName).path) == 0 else {
                    throw SayoError.last("Cannot prepare the app to run inside KlyxSign.")
                }
            }

            try SayoCore.signApp(app: input.app, profile: context.profile, identity: context.identity, options: options) { fraction, _ in
                notify(fraction)
            }
            try SayoCore.zip(prepared.tree, to: staged, level: context.compression)
            let check = work.appendingPathComponent("check", isDirectory: true)
            try SayoCore.unzip(staged, to: check)
            return try RoutedArchive(extracted: check).checkOutput(
                against: input,
                id: context.bundleID,
                profile: context.profile,
                additionalFrameworks: additionalFrameworks
            )
        }.value
    }

    nonisolated private static func resolveHookFramework() -> URL? {
        guard let frameworksURL = Bundle.main.privateFrameworksURL else { return nil }
        let fm = FileManager.default
        for candidateName in ["CydiaSubstrate.framework", "KlyxSubstrate.framework"] {
            let url = frameworksURL.appendingPathComponent(candidateName)
            if fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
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
