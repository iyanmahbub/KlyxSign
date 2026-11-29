//
//  SpringBoardInstallService.swift
//  KlyxSign/Services
//
//  Takes a freshly signed IPA and gets it onto the home screen.
//
//  TWO INSTALL PATHS, PICKED THE WAY THE SIGNED LIBRARY PICKS THEM
//  --------------------------------------------------------------
//  The vendored signer already owns this decision for its own Signed-apps screen
//  (`Installer.usesPairing` / `Installer.install`, Engines/KlyxSignerUI): a free
//  Apple ID profile may require the pairing tunnel; everything else can use the
//  local HTTPS manifest service (InstallServer + itms-services) when compatible.
//  Device builds link the tunnel; a simulator cannot use it.
//  This service reuses the engine decisions rather than reimplementing them, and
//  registers the artifact in the signed library first so the vendored screen can re-install or remove it later.
//

import Foundation

@MainActor
final class SpringBoardInstallService {

    static let shared = SpringBoardInstallService()
    private let journal = DeliveryAttemptJournal.shared

    private init() {}

    /// Registers `ipa` in the signed library and installs it. `progress` reports
    /// (percent 0...100, stage) while the tunnel path uploads.
    ///
    /// Returns a user-facing outcome line.
    func install(signedIPA artifact: SignedIPAArtifact,
                 requireTunnel: Bool,
                 device: DeviceInstallPort?,
                 progress: @escaping (Int, String) -> Void) async throws -> String {
        let state = AppState.shared
        let ipa = artifact.url

        guard artifact.metadata.bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") != .orderedSame else {
            throw SayoError("This install would replace KlyxSign itself.")
        }
        let fm = FileManager.default
        // The attribute value is bridged from NSNumber; `as? Int64` does the
        // conversion without naming the Objective-C type (legacy_objc_type).
        let size = (try? fm.attributesOfItem(atPath: ipa.path)[.size]) as? Int64 ?? 0
        let viaAppleID = artifact.viaAppleID
        let record = SignedApp(id: UUID(),
                               libraryID: nil,
                               name: artifact.metadata.displayName,
                               bundleID: artifact.metadata.bundleID,
                               version: artifact.metadata.version,
                               certificateName: artifact.certificateName,
                               signedAt: Date(),
                               ipaFile: ipa.lastPathComponent,
                               size: size,
                               tweaks: [],
                               viaAppleID: viaAppleID, certificateID: artifact.certificateID,
                               localProvision: artifact.localProvision, validUntil: artifact.validUntil)
        state.signed.insert(record, at: 0)
        state.save()

        if artifact.localProvision {
            AppState.remindBeforeExpiry(record)
        }

        // Profile type, not the enrollment method: an imported P12 can also
        // have a free (LocalProvision) profile. Never silently try OTA for it.
        let requiresPairing = requireTunnel || Installer.usesPairing(record, state: state)
        if requiresPairing {
            try await installPairedArtifact(ipa, bundleID: artifact.metadata.bundleID,
                                            version: artifact.metadata.version,
                                            device: device, progress: progress)
            return "The device transport reported completion. Check the Home Screen and launch the app; this is not an installation receipt."
        }

        let attempt = try journal.begin(bundleID: artifact.metadata.bundleID,
                                        version: artifact.metadata.version,
                                        ipaURL: ipa,
                                        channel: .overTheAir)
        defer { journal.finishInMemory(attempt.id) }
        // Over the air: false means iOS was asked to show its confirmation UI.
        // The app cannot observe the user's decision or the OS install result.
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
        let attempt = try journal.begin(bundleID: bundleID, version: version,
                                        ipaURL: ipa, channel: .pairedDevice)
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
                // A thrown post-dispatch error is not proof the device did nothing.
                try? journal.transition(attempt.id, to: .outcomeUnknown)
            }
            throw error
        }
    }
}
