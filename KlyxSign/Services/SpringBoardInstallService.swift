//
//  SpringBoardInstallService.swift
//  KlyxSign/Services
//
//  Takes a freshly signed IPA and gets it onto the home screen (new install or
//  in-place upgrade preserving app container data), recording the signing recipe
//  so 1-Tap In-Place Refresh can re-apply saved overrides and tweaks later.
//

import Foundation
import KlyxShared

@MainActor
final class SpringBoardInstallService: SpringBoardInstallPort {

    static let shared = SpringBoardInstallService()
    var keptOriginals: KeptOriginalsStore?
    /// Dual-path delivery coordinator, wired by `DependencyContainer`. When
    /// present, delivery goes through it (tunnel with loopback OTA fallback);
    /// when nil, the legacy Installer path below runs unchanged.
    var delivery: AppDeliveryPort?
    private let journal = DeliveryAttemptJournal.shared

    private init() {}

    /// Registers `artifact` in the signed library and installs it.
    func install(signedIPA artifact: SignedIPAArtifact,
                 requireTunnel: Bool,
                 device: DeviceInstallPort?,
                 progress: @escaping (Int, String) -> Void) async throws -> String {
        let record = try upsertSignedRecord(
            existingAppID: nil,
            artifact: artifact,
            requireTunnel: requireTunnel
        )
        return try await dispatchDelivery(
            record: record,
            artifact: artifact,
            requireTunnel: requireTunnel,
            device: device,
            progress: progress
        )
    }

    /// Updates an existing signed app record in-place and triggers an iOS in-place upgrade,
    /// preserving the installed app's container data.
    func installUpgrade(existingAppID: UUID,
                        signedIPA artifact: SignedIPAArtifact,
                        requireTunnel: Bool,
                        device: DeviceInstallPort?,
                        progress: @escaping (Int, String) -> Void) async throws -> String {
        let record = try upsertSignedRecord(
            existingAppID: existingAppID,
            artifact: artifact,
            requireTunnel: requireTunnel
        )
        return try await dispatchDelivery(
            record: record,
            artifact: artifact,
            requireTunnel: requireTunnel,
            device: device,
            progress: progress
        )
    }

    @discardableResult
    func upsertSignedRecord(existingAppID: UUID?,
                            artifact: SignedIPAArtifact,
                            requireTunnel: Bool,
                            state: AppState = .shared) throws -> SignedApp {
        let ipa = artifact.url
        guard artifact.metadata.bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") != .orderedSame else {
            throw KlyxSignError("This install would replace KlyxSign itself.")
        }
        let fm = FileManager.default
        let size = (try? fm.attributesOfItem(atPath: ipa.path)[.size]) as? Int64 ?? 0
        let resolvedID = existingAppID ?? UUID()
        let existingIdx = state.signed.firstIndex { $0.id == resolvedID }
        let existingRecord = existingIdx.map { state.signed[$0] }

        if let oldRecord = existingRecord {
            let oldURL = state.ipaURL(oldRecord)
            if oldURL.standardizedFileURL != ipa.standardizedFileURL {
                try? fm.removeItem(at: oldURL)
            }
        }

        let mergedTweaks = artifact.appliedTweaks.isEmpty ? (existingRecord?.tweaks ?? []) : artifact.appliedTweaks
        let record = SignedApp(
            id: resolvedID,
            libraryID: existingRecord?.libraryID,
            name: artifact.metadata.displayName,
            bundleID: artifact.metadata.bundleID,
            version: artifact.metadata.version,
            certificateName: artifact.certificateName,
            signedAt: Date(),
            ipaFile: ipa.lastPathComponent,
            size: size,
            tweaks: mergedTweaks,
            viaAppleID: artifact.viaAppleID,
            certificateID: artifact.certificateID,
            localProvision: artifact.localProvision,
            validUntil: artifact.validUntil,
            container: existingRecord?.container
        )

        if let idx = existingIdx {
            state.signed[idx] = record
        } else {
            state.signed.insert(record, at: 0)
        }
        state.save()

        if artifact.localProvision {
            AppState.remindBeforeExpiry(record)
        }

        let originalBundleID = artifact.originalBundleID.isEmpty
            ? artifact.metadata.bundleID
            : artifact.originalBundleID
        let recipe = SavedAppSigningRecipe(
            appID: record.id.uuidString,
            originalSHA256Hex: artifact.originalSHA256Hex.isEmpty ? nil : artifact.originalSHA256Hex,
            originalBundleID: originalBundleID,
            effectiveBundleID: artifact.metadata.bundleID,
            displayName: artifact.metadata.displayName,
            overrides: artifact.overrides,
            injectedTweaks: mergedTweaks,
            targetMode: record.container == true ? .guestContainer : .springBoard,
            requireTunnel: requireTunnel,
            guestRelativePath: nil,
            updatedAt: Date()
        )
        keptOriginals?.saveRecipe(recipe)
        return record
    }

    private func dispatchDelivery(record: SignedApp,
                                  artifact: SignedIPAArtifact,
                                  requireTunnel: Bool,
                                  device: DeviceInstallPort?,
                                  progress: @escaping (Int, String) -> Void) async throws -> String {
        let state = AppState.shared
        let ipa = artifact.url
        let requiresPairing = requireTunnel || Installer.usesPairing(record, state: state)
        if let delivery {
            let outcome = try await delivery.deliver(
                signedIPA: ipa,
                bundleID: artifact.metadata.bundleID,
                version: artifact.metadata.version,
                displayName: artifact.metadata.displayName,
                requireTunnel: requiresPairing
            ) { deliveryProgress in
                progress(Int(deliveryProgress.fraction * 100), deliveryProgress.stage)
            }
            return outcome.message
        }
        if requiresPairing {
            try await installPairedArtifact(
                ipa,
                bundleID: artifact.metadata.bundleID,
                version: artifact.metadata.version,
                device: device,
                progress: progress
            )
            return "The device transport reported completion. Check the Home Screen and launch the app; this is not an installation receipt."
        }

        let attempt = try journal.begin(
            bundleID: artifact.metadata.bundleID,
            version: artifact.metadata.version,
            ipaURL: ipa,
            channel: .overTheAir
        )
        defer { journal.finishInMemory(attempt.id) }
        do {
            let handledByTunnel = try await Installer.install(record, state: state)
            try? journal.transition(attempt.id, to: handledByTunnel ? .transportReported : .awaitingUserConfirmation)
            return handledByTunnel
                ? "The device transport reported completion. Check the Home Screen; this is not an installation receipt."
                : "Installation requested for \(artifact.metadata.displayName). Confirm the iOS prompt and check the Home Screen."
        } catch {
            try? journal.transition(attempt.id, to: .outcomeUnknown)
            throw error
        }
    }

    /// Tracks both the confirmed IPA route and the legacy signed-library paired
    /// reinstall route through the same outcome classification.
    func installPairedArtifact(_ ipa: URL,
                               bundleID: String,
                               version: String,
                               device: DeviceInstallPort?,
                               progress: @escaping (Int, String) -> Void) async throws {
        let attempt = try journal.begin(
            bundleID: bundleID,
            version: version,
            ipaURL: ipa,
            channel: .pairedDevice
        )
        defer { journal.finishInMemory(attempt.id) }
        try journal.transition(attempt.id, to: .devicePending)
        guard let device else {
            try journal.transition(attempt.id, to: .failedBeforeDispatch)
            throw DeviceInstallError.unavailable
        }
        do {
            try await device.install(signedIPA: ipa, progress: progress)
            try? journal.transition(attempt.id, to: .transportReported)
        } catch {
            if let installError = error as? DeviceInstallError {
                switch installError {
                case .unavailable, .notPaired, .busy, .preflightFailure:
                    try? journal.transition(attempt.id, to: .failedBeforeDispatch)
                case .outcomeUnknown:
                    try? journal.transition(attempt.id, to: .outcomeUnknown)
                }
            } else {
                try? journal.transition(attempt.id, to: .outcomeUnknown)
            }
            throw error
        }
    }
}
