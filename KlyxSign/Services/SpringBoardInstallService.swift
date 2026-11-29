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
//  The default build has no tunnel library, so tunnel-required routes are rejected.
//  This service reuses the engine decisions rather than reimplementing them, and
//  rather than reimplementing either, and registers the artifact in the signed
//  library first so the vendored screen can re-install or remove it later.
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
    func install(signedIPA ipa: URL,
                 name: String,
                 bundleID: String,
                 version: String,
                 progress: @escaping (Int, String) -> Void) async throws -> String {
        let state = AppState.shared

        // iOS refuses to replace the app serving an OTA install; the vendored
        // installer checks this and explains it, so let it.
        let fm = FileManager.default
        // The attribute value is bridged from NSNumber; `as? Int64` does the
        // conversion without naming the Objective-C type (legacy_objc_type).
        let size = (try? fm.attributesOfItem(atPath: ipa.path)[.size]) as? Int64 ?? 0
        let viaAppleID = state.selectedCertificate?.fromAppleID ?? false
        let record = SignedApp(id: UUID(),
                               libraryID: nil,
                               name: name,
                               bundleID: bundleID,
                               version: version,
                               certificateName: state.selectedCertificate?.nickname ?? "Certificate",
                               signedAt: Date(),
                               ipaFile: ipa.lastPathComponent,
                               size: size,
                               tweaks: [],
                               viaAppleID: viaAppleID)
        let requiresPairingTunnel = Installer.usesPairing(record, state: state)
        guard !requiresPairingTunnel || DeviceInstallService.pairingTunnelAvailableInThisBuild else {
            throw DeviceInstallError.tunnelUnavailableInBuild
        }
        state.signed.insert(record, at: 0)
        state.save()

        if viaAppleID {
            // Free profiles expire in 7 days: the same reminder the signer's own
            // flow installs (AppState.remindBeforeExpiry).
            AppState.remindBeforeExpiry(record)
        }

        if requiresPairingTunnel {
            try await DeviceLink.install(ipa: ipa,
                                         address: state.settings.tunnelAddress,
                                         port: 49152) { percent, stage in
                progress(percent, stage)
            }
            return "Installed over the pairing tunnel."
        }

        // Over the air: returns false when iOS now shows its own install prompt
        // (and true when the tunnel path handled it inside `install`).
        let handledByTunnel = try await Installer.install(record, state: state)
        return handledByTunnel
            ? "Installed over the pairing tunnel."
            : "iOS is asking to install \(name). Confirm the prompt to finish."
    }
}
