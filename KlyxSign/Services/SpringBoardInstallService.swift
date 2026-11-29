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
                               viaAppleID: viaAppleID)
        state.signed.insert(record, at: 0)
        state.save()

        if viaAppleID {
            // Free profiles expire in 7 days: the same reminder the signer's own
            // flow installs (AppState.remindBeforeExpiry).
            AppState.remindBeforeExpiry(record)
        }

        // Profile type, not the enrollment method: an imported P12 can also
        // have a free (LocalProvision) profile. Never silently try OTA for it.
        let requiresPairing = requireTunnel || artifact.localProvision || Installer.usesPairing(record, state: state)
        if requiresPairing {
            guard let device else { throw DeviceInstallError.unavailable }
            try await device.install(signedIPA: ipa, progress: progress)
            return "The device installation service reported completion. Check the Home Screen and launch the app."
        }

        // Over the air: returns false when iOS now shows its own install prompt
        // (and true when the tunnel path handled it inside `install`).
        let handledByTunnel = try await Installer.install(record, state: state)
        return handledByTunnel
            ? "The device installation service reported completion."
            : "Installation requested for \(artifact.metadata.displayName). Confirm the iOS prompt and check the Home Screen."
    }
}
