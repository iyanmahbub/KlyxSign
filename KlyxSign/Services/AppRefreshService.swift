//
//  AppRefreshService.swift
//  KlyxSign/Services
//
//  `AppRefreshPort` adapter implementing 1-Tap In-Place Refresh and batch refresh
//  for signed apps and guest containers using immutable cached originals from
//  `KeptOriginalsStore` and saved `SigningOverrides` recipes.
//

import Foundation

@MainActor
final class AppRefreshService: AppRefreshPort, ObservableObject {

    typealias DeliveryHandler = @MainActor (
        UUID,
        SignedIPAArtifact,
        SavedAppSigningRecipe
    ) async throws -> String

    static let expiringThresholdSeconds: TimeInterval = 7 * 86_400

    @Published private(set) var isRefreshing = false
    @Published private(set) var refreshingAppID: String?
    var onChange: (() -> Void)?

    private let signing: SigningEnginePort
    private let keptOriginals: KeptOriginalsStore
    private let containers: ContainerRuntimeService?
    private let trustPort: CertificateTrustPort?
    private let crashGuard: TweakCrashGuardPort?
    private let deviceProvider: () -> DeviceInstallPort?
    private let stateProvider: () -> AppState
    private let deliveryHandler: DeliveryHandler?

    init(dependencies: Dependencies) {
        self.signing = dependencies.signing
        self.keptOriginals = dependencies.keptOriginals
        self.containers = dependencies.containers
        self.trustPort = dependencies.trustPort
        self.crashGuard = dependencies.crashGuard
        self.deviceProvider = dependencies.deviceProvider
        self.stateProvider = dependencies.stateProvider
        self.deliveryHandler = dependencies.deliveryHandler
    }

    struct Dependencies {
        let signing: SigningEnginePort
        let keptOriginals: KeptOriginalsStore
        var containers: ContainerRuntimeService?
        var trustPort: CertificateTrustPort?
        var crashGuard: TweakCrashGuardPort?
        var deviceProvider: () -> DeviceInstallPort? = { nil }
        var stateProvider: () -> AppState = { AppState.shared }
        var deliveryHandler: DeliveryHandler?
    }

    func refreshSignedApp(appID: String) async throws -> AppRefreshResult {
        try await performRefresh(appID: appID, suppliedIPA: nil)
    }

    func refreshSignedApp(appID: String, suppliedIPA: URL) async throws -> AppRefreshResult {
        try await performRefresh(appID: appID, suppliedIPA: suppliedIPA)
    }

    func refreshAllExpiring() async -> BatchRefreshReport {
        let state = stateProvider()
        let now = Date()
        let candidates = state.signed.filter { app in
            isRefreshCandidate(app, now: now, state: state)
        }
        guard !candidates.isEmpty else {
            return BatchRefreshReport(
                attempted: 0,
                refreshed: 0,
                missingOriginals: [],
                failures: []
            )
        }

        var refreshedCount = 0
        var missingOriginals: [String] = []
        var failures: [String] = []

        for candidate in candidates {
            do {
                _ = try await performRefresh(appID: candidate.id.uuidString, suppliedIPA: nil)
                refreshedCount += 1
            } catch let error as AppRefreshError where error.needsIPAPick {
                missingOriginals.append(candidate.name)
            } catch {
                failures.append("\(candidate.name): \(error.localizedDescription)")
            }
        }
        onChange?()
        return BatchRefreshReport(
            attempted: candidates.count,
            refreshed: refreshedCount,
            missingOriginals: missingOriginals,
            failures: failures
        )
    }

    // MARK: - Core Flow

    private func performRefresh(appID: String, suppliedIPA: URL?) async throws -> AppRefreshResult {
        guard !isRefreshing else {
            throw SayoError("Another refresh is already running.")
        }
        guard let appUUID = UUID(uuidString: appID),
              let existingApp = stateProvider().signed.first(where: { $0.id == appUUID }) else {
            throw AppRefreshError.appNotFound(appID)
        }
        guard let activeCertID = resolveActiveCertificateID() else {
            throw AppRefreshError.noActiveIdentity(signing.readinessNote)
        }

        isRefreshing = true
        refreshingAppID = appID
        defer {
            isRefreshing = false
            refreshingAppID = nil
            onChange?()
        }

        let recipe = resolvedRecipe(for: existingApp)
        let stagedOriginal = try prepareOriginalSource(
            existingApp: existingApp,
            recipe: recipe,
            suppliedIPA: suppliedIPA
        )
        defer {
            if let cleanup = stagedOriginal.temporaryDirectory {
                try? FileManager.default.removeItem(at: cleanup)
            }
        }

        let inspection = try await inspectOriginalIPA(
            at: stagedOriginal.url,
            overrides: recipe.overrides
        )
        if suppliedIPA != nil,
           inspection.bundleID.caseInsensitiveCompare(recipe.originalBundleID) != .orderedSame {
            throw AppRefreshError.bundleIDMismatch(
                expected: recipe.originalBundleID,
                actual: inspection.bundleID
            )
        }
        if let suppliedURL = stagedOriginal.suppliedCopy {
            _ = keptOriginals.storeOriginalIfEnabled(
                from: suppliedURL,
                bundleID: inspection.bundleID,
                displayName: existingApp.name,
                version: inspection.version
            )
        }

        let request = buildSignRequest(
            appID: appID,
            reviewed: inspection.reviewed,
            originalBundleID: inspection.bundleID,
            certificateID: activeCertID,
            recipe: recipe
        )
        return try await completeRefresh(
            appUUID: appUUID,
            originalBundleID: inspection.bundleID,
            request: request,
            recipe: recipe
        )
    }

    private func completeRefresh(
        appUUID: UUID,
        originalBundleID: String,
        request: ArchiveSignRequest,
        recipe: SavedAppSigningRecipe
    ) async throws -> AppRefreshResult {
        let appID = appUUID.uuidString
        let artifact = try await signing.sign(request)
        let mergedTweaks = artifact.appliedTweaks.isEmpty ? recipe.injectedTweaks : artifact.appliedTweaks
        let resolvedSHA = artifact.originalSHA256Hex.isEmpty ? recipe.originalSHA256Hex : artifact.originalSHA256Hex
        let updatedRecipe = SavedAppSigningRecipe(
            appID: appID,
            originalSHA256Hex: resolvedSHA,
            originalBundleID: originalBundleID,
            effectiveBundleID: artifact.metadata.bundleID,
            displayName: artifact.metadata.displayName,
            overrides: recipe.overrides,
            injectedTweaks: mergedTweaks,
            targetMode: recipe.targetMode,
            requireTunnel: recipe.requireTunnel,
            guestRelativePath: recipe.guestRelativePath,
            updatedAt: Date()
        )
        let outcomeMessage = try await deliverRefreshedArtifact(
            appUUID: appUUID,
            artifact: artifact,
            recipe: updatedRecipe
        )
        keptOriginals.saveRecipe(updatedRecipe)

        return AppRefreshResult(
            appID: appID,
            displayName: artifact.metadata.displayName,
            bundleID: artifact.metadata.bundleID,
            targetMode: updatedRecipe.targetMode,
            certificateName: artifact.certificateName,
            validUntil: artifact.validUntil,
            appliedOverrides: recipe.overrides,
            appliedTweaks: mergedTweaks,
            outcomeMessage: outcomeMessage
        )
    }

    private func resolveActiveCertificateID() -> UUID? {
        if let selected = signing.selectedID {
            return selected
        }
        let state = stateProvider()
        return state.settings.selectedCertificate ?? state.certificates.first?.id
    }

    private func resolvedRecipe(for app: SignedApp) -> SavedAppSigningRecipe {
        let appID = app.id.uuidString
        if let saved = keptOriginals.recipe(forAppID: appID, fallbackBundleID: app.bundleID) {
            return saved
        }
        return SavedAppSigningRecipe(
            appID: appID,
            originalSHA256Hex: nil,
            originalBundleID: app.bundleID,
            effectiveBundleID: app.bundleID,
            displayName: app.name,
            overrides: .none,
            injectedTweaks: app.tweaks,
            targetMode: app.container == true ? .guestContainer : .springBoard,
            requireTunnel: false,
            guestRelativePath: nil,
            updatedAt: app.signedAt
        )
    }

    private func prepareOriginalSource(
        existingApp: SignedApp,
        recipe: SavedAppSigningRecipe,
        suppliedIPA: URL?
    ) throws -> StagedOriginal {
        if let suppliedIPA {
            let scoped = suppliedIPA.startAccessingSecurityScopedResource()
            defer { if scoped { suppliedIPA.stopAccessingSecurityScopedResource() } }
            let tempDir = KlyxPaths.work.appendingPathComponent("supplied-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            let localCopy = tempDir.appendingPathComponent(suppliedIPA.lastPathComponent)
            try FileManager.default.copyItem(at: suppliedIPA, to: localCopy)
            return StagedOriginal(url: localCopy, suppliedCopy: localCopy, temporaryDirectory: tempDir)
        }

        do {
            let verified = try keptOriginals.resolveOriginal(
                sha256Hex: recipe.originalSHA256Hex,
                bundleID: recipe.originalBundleID,
                appID: existingApp.id.uuidString,
                appName: existingApp.name
            )
            return StagedOriginal(
                url: verified.reviewedIPA.url,
                suppliedCopy: nil,
                temporaryDirectory: nil
            )
        } catch let error as AppRefreshError {
            if case .originalCorrupted = error {
                throw error
            }
            let state = stateProvider()
            if let libID = existingApp.libraryID,
               let libApp = state.library.first(where: { $0.id == libID }) {
                let libRoot = Paths.library.appendingPathComponent(libApp.id.uuidString, isDirectory: true)
                let appDir = state.appURL(libApp)
                if FileManager.default.fileExists(atPath: appDir.path) {
                    let tempDir = KlyxPaths.work.appendingPathComponent("library-repack-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
                    let repackedIPA = tempDir.appendingPathComponent("\(libApp.id.uuidString).ipa")
                    try SayoCore.zip(libRoot, to: repackedIPA, level: 0)
                    return StagedOriginal(url: repackedIPA, suppliedCopy: nil, temporaryDirectory: tempDir)
                }
            }
            throw error
        }
    }

    private func inspectOriginalIPA(at url: URL,
                                    overrides: SigningOverrides) async throws -> InspectedOriginal {
        try await Task.detached(priority: .userInitiated) {
            let work = KlyxPaths.work.appendingPathComponent("refresh-inspect-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: work) }
            let copy = try WorkingCopyStripper.prepareWorkingCopy(
                from: url,
                into: work,
                overrides: overrides
            )
            let archive = try RoutedArchive(extracted: copy.tree)
            return InspectedOriginal(
                reviewed: copy.receipt,
                bundleID: archive.plan.bundleID,
                version: archive.plan.version
            )
        }.value
    }

    private func buildSignRequest(
        appID: String,
        reviewed: ReviewedIPA,
        originalBundleID: String,
        certificateID: UUID,
        recipe: SavedAppSigningRecipe
    ) -> ArchiveSignRequest {
        let customID = (!recipe.effectiveBundleID.isEmpty && recipe.effectiveBundleID != originalBundleID)
            ? recipe.effectiveBundleID
            : nil
        let skipTweaksOnce = (crashGuard?.consumeSafeLaunchBypass(for: appID) == true)
            || (crashGuard?.consumeSafeLaunchBypass(for: recipe.effectiveBundleID) == true)
        let fm = FileManager.default
        let tweakURLs: [URL]
        if skipTweaksOnce {
            tweakURLs = []
        } else {
            tweakURLs = recipe.injectedTweaks.compactMap { tweakName -> URL? in
                let url = KlyxPaths.tweaks.appendingPathComponent(tweakName)
                return fm.fileExists(atPath: url.path) ? url : nil
            }
        }
        return ArchiveSignRequest(
            input: reviewed,
            expectedBundleID: originalBundleID,
            certificateID: certificateID,
            overrides: recipe.overrides,
            customBundleID: customID,
            injectedTweaks: tweakURLs,
            targetContainer: recipe.targetMode == .guestContainer
        )
    }

    private func deliverRefreshedArtifact(
        appUUID: UUID,
        artifact: SignedIPAArtifact,
        recipe: SavedAppSigningRecipe
    ) async throws -> String {
        if let deliveryHandler {
            _ = try SpringBoardInstallService.shared.upsertSignedRecord(
                existingAppID: appUUID,
                artifact: artifact,
                requireTunnel: recipe.requireTunnel,
                state: stateProvider()
            )
            return try await deliveryHandler(appUUID, artifact, recipe)
        }

        if recipe.targetMode == .guestContainer {
            _ = try SpringBoardInstallService.shared.upsertSignedRecord(
                existingAppID: appUUID,
                artifact: artifact,
                requireTunnel: false,
                state: stateProvider()
            )
            if let containers {
                let digest = try ArchiveSnapshot.sha256(of: artifact.url)
                let guestKey = recipe.guestRelativePath ?? artifact.metadata.bundleID
                let updated = try await containers.upgradeGuestInPlace(
                    guestIdentifier: guestKey,
                    from: ReviewedIPA(url: artifact.url, sha256: digest),
                    overrides: .none
                )
                return "Updated \(updated.displayName) inside Containers while preserving guest data."
            }
            return "Refreshed \(artifact.metadata.displayName) in library."
        }

        return try await SpringBoardInstallService.shared.installUpgrade(
            existingAppID: appUUID,
            signedIPA: artifact,
            requireTunnel: recipe.requireTunnel,
            device: deviceProvider(),
            progress: { _, _ in }
        )
    }

    private func isRefreshCandidate(_ app: SignedApp, now: Date, state: AppState) -> Bool {
        if let certID = app.certificateID?.uuidString,
           let cached = trustPort?.cachedStatus(for: certID) {
            switch cached {
            case .revoked, .expired:
                return true
            case .valid, .unknown:
                break
            }
        }
        let matchingCert = app.certificateID.flatMap { id in
            state.certificates.first { $0.id == id }
        }
        if let validUntil = app.validUntil ?? matchingCert?.expires {
            return validUntil.timeIntervalSince(now) <= Self.expiringThresholdSeconds
        }
        return false
    }
}

private struct StagedOriginal {
    let url: URL
    let suppliedCopy: URL?
    let temporaryDirectory: URL?
}

private struct InspectedOriginal {
    let reviewed: ReviewedIPA
    let bundleID: String
    let version: String
}
