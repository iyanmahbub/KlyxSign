import Foundation

/// The confirmed IPA route uses the same identity, profile and SayoCore API as
/// the signer UI, not the legacy ZSigner defaults contract used by LCUtils.
@MainActor
final class SigningEngineService: ObservableObject, SigningEnginePort {
    @Published private(set) var state: SigningState = .idle
    var onProgress: ((Double) -> Void)?
    private let profiles = SelectedSigningProfile()
    private var active: UUID?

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
        let entitlementsOverride = prepared.stripResult.overrideEntitlementsURL
        let metadata = try await Task.detached(priority: .userInitiated) {
            var options = SayoCore.SignOptions()
            options.bundleID = context.bundleID
            options.compression = context.compression
            options.entitlements = entitlementsOverride
            try SayoCore.signApp(app: input.app, profile: context.profile, identity: context.identity, options: options) { fraction, _ in
                notify(fraction)
            }
            // Keep the entire input layout, not just Payload. Verify the archive
            // itself in a fresh tree before publishing it to the signed library.
            try SayoCore.zip(prepared.tree, to: staged, level: context.compression)
            let check = work.appendingPathComponent("check", isDirectory: true)
            try SayoCore.unzip(staged, to: check)
            return try RoutedArchive(extracted: check).checkOutput(against: input, id: context.bundleID, profile: context.profile)
        }.value
        try Task.checkCancellation()
        let url = KlyxPaths.signed.appendingPathComponent(job.uuidString + ".ipa")
        try fm.moveItem(at: staged, to: url)
        return SignedIPAArtifact(url: url, metadata: metadata, certificateID: context.certificate.id,
                                 certificateName: context.certificate.nickname, viaAppleID: context.certificate.fromAppleID,
                                 localProvision: context.localProvision, validUntil: context.validUntil)
    }
}
