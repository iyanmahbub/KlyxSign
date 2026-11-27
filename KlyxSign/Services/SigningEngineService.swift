//
//  SigningEngineService.swift
//  KlyxSign
//
//  `SigningEnginePort` implementation. The single place in the app that reaches the
//  C signer.
//
//  WHAT THE SHIM ACTUALLY OFFERS
//  ----------------------------
//  `KlyxSign/Services/KlyxSignerShim.h` replaces the vendored `zsigner.h`, so the type
//  Swift sees is `ZSigner` (Objective-C), with these class methods:
//
//      +signWithAppPath:bundleId:cert:pass:completionHandler: -> NSProgress
//      +adhocSignMachOAtPath:bundleId:entitlementData:        -> BOOL
//      +checkCert:pass:completionHandler:                     -> int
//      +getTeamIdWithCert:pass:                             -> NSString?
//
//  There is no `isSigningAvailable` and no `signIPA`; this adapter was written against
//  an invented interface. The readiness check is therefore derived from the real API
//  instead of assumed: a certificate must be present in the shared suite (which is what
//  `KlyxCertificateData()` reads) and the `.p12` must unlock. `checkCert` answers exactly
//  that, so "can we sign at all" is a question the engine can answer, not a constant.
//
//  The `.mobileprovision` half of a run is passed as NULL by the shim on purpose: it
//  keeps the app's existing entitlements. Adding one is a product decision that needs a
//  profile picker, so it is out of scope here and is stated in README's Known gaps
//  rather than faked.
//

import Foundation

@MainActor
final class SigningEngineService: ObservableObject, SigningEnginePort {

    @Published private(set) var state: SigningState = .idle

    /// True when a usable certificate is reachable. Asked of the engine, not assumed.
    var isReady: Bool { certificateStatus().isUsable }

    var readinessNote: String { certificateStatus().reason }

    /// Kept alive for the duration of a run so progress reaches the Live Activity.
    private var progressObservation: NSKeyValueObservation?

    func sign(ipa: URL) async throws -> URL {
        let status = certificateStatus()
        guard status.isUsable else {
            throw SigningUnavailable.noCertificate(status.reason)
        }
        guard let (certificate, password) = certificateMaterial() else {
            throw SigningUnavailable.noCertificate(status.reason)
        }

        state = .running(progress: 0)

        // The header is NS_ASSUME_NONNULL, so Swift cannot pass nil for cert/pass even
        // though the implementation would accept it. The material is therefore handed
        // over explicitly — the same bytes the readiness check just unlocked.
        let bundleID = Self.bundleIdentifier(of: ipa)
        let outcome: (Bool, NSError?) = await withCheckedContinuation { continuation in
            let progress = ZSigner.sign(withAppPath: ipa.path,
                                        bundleId: bundleID,
                                        cert: certificate,
                                        pass: password) { success, error in
                continuation.resume(returning: (success, error))
            }
            // `signWithAppPath:` returns immediately with a live progress object; the
            // completion fires on the main queue when the background sign finishes.
            progressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] observed, _ in
                let fraction = observed.fractionCompleted
                Task { @MainActor in self?.state = .running(progress: fraction) }
            }
        }
        progressObservation = nil

        if outcome.0 {
            // The shim signs the bundle in place: `sayo_sign_app` rewrites the .app.
            state = .finished(output: ipa)
            return ipa
        }
        let reason = outcome.1?.localizedDescription
            ?? "The signing engine reported failure without an error."
        state = .failed(reason: reason)
        throw SigningUnavailable.engineFailed(reason)
    }

    // MARK: - Readiness

    struct CertificateStatus {
        var isUsable: Bool
        var reason: String
    }

    /// The `.p12` bytes and password the signer reads, mirrored into the app-group suite
    /// by `CertificateSyncService`. Lookup order matches `KlyxCertificateData()`.
    private func certificateMaterial() -> (Data, String)? {
        let suite = UserDefaults(suiteName: Klyx.appGroupID)
        let data = suite?.data(forKey: "LCCertificateData") ?? UserDefaults.standard.data(forKey: "LCCertificateData")
        guard let data else { return nil }
        let password = suite?.string(forKey: "LCCertificatePassword")
            ?? UserDefaults.standard.string(forKey: "LCCertificatePassword")
            ?? ""
        return (data, password)
    }

    /// Asks the shim to unlock the mirrored certificate. Synchronous on purpose: it is
    /// called from `isReady`, which SwiftUI reads while building a view, and
    /// `+checkCert:pass:completionHandler:` returns its result directly — the completion
    /// handler is an asynchronously dispatched duplicate, so it is deliberately not used
    /// here (reading a value the handler sets would race with the return).
    func certificateStatus() -> CertificateStatus {
        guard let (data, password) = certificateMaterial() else {
            return CertificateStatus(
                isUsable: false,
                reason: "No certificate is available to the signing engine yet. Import one in Certificates first."
            )
        }
        let code = ZSigner.checkCert(data, pass: password, completionHandler: nil)
        if code == 0 {
            return CertificateStatus(isUsable: true, reason: "Certificate unlocked.")
        }
        return CertificateStatus(
            isUsable: false,
            reason: "The certificate could not be unlocked (the engine returned \(code)). "
                + "It may have expired, or its password may have changed."
        )
    }

    /// The bundle id the signer should stamp. Taken from the IPA's Info.plist so the
    /// caller does not have to pass it; falls back to the file name.
    private static func bundleIdentifier(of ipa: URL) -> String {
        let plist = ipa.appendingPathComponent("Payload")
        let fm = FileManager.default
        if let first = (try? fm.contentsOfDirectory(at: plist, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension == "app" }),
           let info = NSDictionary(contentsOf: first.appendingPathComponent("Info.plist")),
           let identifier = info["CFBundleIdentifier"] as? String {
            return identifier
        }
        return ipa.deletingPathExtension().lastPathComponent
    }
}

enum SigningUnavailable: LocalizedError {
    /// The engine is linked but there is no unlocked certificate.
    case noCertificate(String)
    /// The engine ran and failed; the message comes from the C core.
    case engineFailed(String)

    var errorDescription: String? {
        switch self {
        case .noCertificate(let reason):
            return reason
        case .engineFailed(let reason):
            return "Signing failed: \(reason)"
        }
    }
}
