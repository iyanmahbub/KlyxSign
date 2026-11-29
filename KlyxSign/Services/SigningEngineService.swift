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
//      +signIPAAtPath:outputPath:workDir:bundleId:cert:pass:completionHandler:
//      +adhocSignMachOAtPath:bundleId:entitlementData:        -> BOOL
//      +signMachOPathArr:bundleId:cert:pass:completionHandler: -> NSProgress
//      +checkCert:pass:completionHandler:                     -> int
//      +getTeamIdWithCert:pass:                               -> NSString?
//
//  ARCHIVES VS. DIRECTORIES
//  ------------------------
//  `signWithAppPath:` signs an UNPACKED .app directory in place (that is the
//  LCUtils.m contract). An `.ipa`/`.tipa` from the Inbox is a zip, so this service
//  hands it to `signIPAAtPath:...` instead: the shim unpacks it to scratch space,
//  signs the .app inside and re-packs the result into `KlyxPaths.signed`. Treating
//  the archive as a directory (the earlier behaviour) could never work:
//  `sayo_sign_app` wants a directory containing Info.plist.
//
//  READINESS
//  ---------
//  There is no `isSigningAvailable`; the readiness check is derived from the real
//  API instead of assumed: a certificate must be present in the shared suite (which
//  is what the shim reads) and it must unlock. `checkCert` answers exactly that.
//
//  Certificates come in two shapes and both are supported:
//    * a .p12 blob + password ("LCCertificateData" / "LCCertificatePassword"),
//    * an Apple ID certificate: a DER + a keychain key tag
//      ("LCCertificateDER" / "LCCertificateKeyTag"), mirrored by
//      CertificateSyncService. The shim resolves that pair itself, so cert/pass
//      are nil on that path.
//
//  The suite is resolved through `LCSharedUtils.appGroupID()` — the same helper the
//  engines use — so the host and the sandbox cannot read different groups when the
//  app is sideloaded under a store's app group.
//
//  The `.mobileprovision` half of a run is passed as NULL by the shim unless the
//  user stored one under "LCProvisionData": KlyxCoreC then keeps the bundle's own
//  entitlements (its embedded profile, else a minimal wildcard set).
//

import Foundation

@MainActor
protocol SigningEngineClient: AnyObject {
    func checkCertificate(_ certificate: Data?, password: String) -> Int
    func signApp(at path: String,
                 bundleID: String,
                 certificate: Data?,
                 password: String,
                 completion: @escaping (Bool, NSError?) -> Void) -> Progress
    func signIPA(at path: String,
                 outputPath: String,
                 workDirectory: String,
                 bundleID: String?,
                 certificate: Data?,
                 password: String,
                 completion: @escaping (Bool, NSError?) -> Void) -> Progress
}

struct SigningEngineDirectories {
    var work: URL
    var signed: URL

    static var application: SigningEngineDirectories {
        SigningEngineDirectories(work: KlyxPaths.work, signed: KlyxPaths.signed)
    }
}

@MainActor
private final class ZSignerEngineClient: SigningEngineClient {
    func checkCertificate(_ certificate: Data?, password: String) -> Int {
        ZSigner.checkCert(certificate, pass: password, completionHandler: nil)
    }

    func signApp(at path: String,
                 bundleID: String,
                 certificate: Data?,
                 password: String,
                 completion: @escaping (Bool, NSError?) -> Void) -> Progress {
        ZSigner.sign(withAppPath: path,
                     bundleId: bundleID,
                     cert: certificate,
                     pass: password,
                     completionHandler: completion)
    }

    func signIPA(at path: String,
                 outputPath: String,
                 workDirectory: String,
                 bundleID: String?,
                 certificate: Data?,
                 password: String,
                 completion: @escaping (Bool, NSError?) -> Void) -> Progress {
        ZSigner.signIPA(atPath: path,
                        outputPath: outputPath,
                        workDir: workDirectory,
                        bundleId: bundleID,
                        cert: certificate,
                        pass: password,
                        completionHandler: completion)
    }
}

@MainActor
final class SigningEngineService: ObservableObject, SigningEnginePort {

    @Published private(set) var state: SigningState = .idle

    private let engine: SigningEngineClient
    private let materialProvider: (() -> CertificateMaterial?)?
    private let injectedDirectories: SigningEngineDirectories?
    private var directories: SigningEngineDirectories { injectedDirectories ?? .application }

    init(engine: SigningEngineClient? = nil,
         materialProvider: (() -> CertificateMaterial?)? = nil,
         directories: SigningEngineDirectories? = nil) {
        self.engine = engine ?? ZSignerEngineClient()
        self.materialProvider = materialProvider
        self.injectedDirectories = directories
    }

    /// True when a usable certificate is reachable. Asked of the engine, not assumed.
    var isReady: Bool { certificateStatus().isUsable }

    var readinessNote: String { certificateStatus().reason }

    /// Kept alive for the duration of a run so progress reaches the Live Activity.
    private var progressObservation: NSKeyValueObservation?

    /// Composition-layer hook (not part of the port): `DependencyContainer` forwards
    /// these fractions to the Live Activity so a sign shows real progress instead of
    /// flashing 0 → Done.
    var onProgress: ((Double) -> Void)?

    func sign(ipa: URL) async throws -> URL {
        if case .running = state {
            throw SigningUnavailable.alreadySigning
        }

        state = .running(progress: 0)
        do {
            let status = certificateStatus()
            guard status.isUsable else {
                throw SigningUnavailable.noCertificate(status.reason)
            }
            guard let material = certificateMaterial() else {
                throw SigningUnavailable.noCertificate(status.reason)
            }

            let fm = FileManager.default
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: ipa.path, isDirectory: &isDirectory) else {
                throw SigningUnavailable.engineFailed("The file to sign no longer exists.")
            }

            let output: URL
            if isDirectory.boolValue {
                // An unpacked .app: the shim signs it in place (the LCUtils.m contract).
                output = try await signInPlace(app: ipa, material: material)
            } else {
                output = try await signArchive(archive: ipa, material: material)
            }

            state = .finished(output: output)
            return output
        } catch {
            progressObservation = nil
            state = .failed(reason: error.localizedDescription)
            throw error
        }
    }

    private func signInPlace(app: URL, material: CertificateMaterial) async throws -> URL {
        let outcome: (Bool, (any Error)?) = await withCheckedContinuation { continuation in
            // Empty bundle id: the engine keeps the bundle's own CFBundleIdentifier,
            // which is what a re-sign must do (the shim maps "" to opts.bundle_id = NULL).
            let progress = engine.signApp(at: app.path,
                                          bundleID: "",
                                          certificate: material.p12,
                                          password: material.password) { success, error in
                continuation.resume(returning: (success, error))
            }
            observe(progress)
        }
        progressObservation = nil
        if outcome.0 { return app }
        throw SigningUnavailable.engineFailed(outcome.1?.localizedDescription
            ?? "The signing engine reported failure without an error.")
    }

    private func signArchive(archive: URL, material: CertificateMaterial) async throws -> URL {
        let fm = FileManager.default
        let work = directories.work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // Re-pack under the original file name into the Signed library, never over
        // the input (which may live in the same folder when re-signing).
        let fileExtension = archive.pathExtension.isEmpty ? "ipa" : archive.pathExtension
        let baseName = archive.deletingPathExtension().lastPathComponent
        var output = directories.signed.appendingPathComponent(archive.lastPathComponent)
        if output.standardizedFileURL == archive.standardizedFileURL {
            output = directories.signed
                .appendingPathComponent(baseName + "-signed")
                .appendingPathExtension(fileExtension)
        }
        // Never destroy an earlier successful artifact when signing the same input
        // again. Pick a fresh destination instead of deleting a collision.
        if fm.fileExists(atPath: output.path) {
            output = directories.signed
                .appendingPathComponent(baseName + "-signed-" + UUID().uuidString)
                .appendingPathExtension(fileExtension)
        }

        let outcome: (Bool, (any Error)?) = await withCheckedContinuation { continuation in
            let progress = engine.signIPA(at: archive.path,
                                          outputPath: output.path,
                                          workDirectory: work.path,
                                          bundleID: nil,
                                          certificate: material.p12,
                                          password: material.password) { success, error in
                continuation.resume(returning: (success, error))
            }
            observe(progress)
        }
        progressObservation = nil

        if outcome.0 {
            guard fm.fileExists(atPath: output.path) else {
                throw SigningUnavailable.engineFailed("The engine reported success but wrote no output.")
            }
            return output
        }
        // A failed engine run can leave a partial IPA behind. Remove it, and report
        // explicitly if cleanup fails rather than silently presenting a clean failure.
        let reason = outcome.1?.localizedDescription
            ?? "The signing engine reported failure without an error."
        if fm.fileExists(atPath: output.path) {
            do {
                try fm.removeItem(at: output)
            } catch {
                throw SigningUnavailable.engineFailed(
                    "\(reason) A partial output named \(output.lastPathComponent) could not be removed: \(error.localizedDescription)")
            }
        }
        throw SigningUnavailable.engineFailed(reason)
    }

    private func observe(_ progress: Progress) {
        // `signWithAppPath:` / `signIPAAtPath:` return immediately with a live
        // progress object; the completion fires on the main queue when the
        // background sign finishes.
        progressObservation = progress.observe(\.fractionCompleted, options: [.new]) { [weak self] observed, _ in
            let fraction = observed.fractionCompleted
            Task { @MainActor in
                self?.state = .running(progress: fraction)
                self?.onProgress?(fraction)
            }
        }
    }

    // MARK: - Readiness

    struct CertificateStatus {
        var isUsable: Bool
        var reason: String
    }

    struct CertificateMaterial {
        /// The .p12 blob; nil for Apple ID certificates (DER + keychain key tag).
        var p12: Data?
        var password: String
    }

    /// The suite the engines read, resolved exactly as `+[LCSharedUtils appGroupID]`
    /// resolves it. `LCUtils.m` falls back to standard defaults when the group is
    /// missing; the same order is used here.
    private static var engineDefaults: UserDefaults? {
        guard let group = LCSharedUtils.appGroupID(), !group.isEmpty, group != "Unknown" else { return nil }
        return UserDefaults(suiteName: group)
    }

    private static func engineValue<T>(_ key: String, as type: T.Type) -> T? {
        (engineDefaults?.object(forKey: key) as? T) ?? (UserDefaults.standard.object(forKey: key) as? T)
    }

    /// The certificate material the signer reads. Nil when nothing is configured.
    private func certificateMaterial() -> CertificateMaterial? {
        if let materialProvider { return materialProvider() }
        if let data: Data = Self.engineValue("LCCertificateData", as: Data.self), !data.isEmpty {
            let password: String = Self.engineValue("LCCertificatePassword", as: String.self) ?? ""
            return CertificateMaterial(p12: data, password: password)
        }
        // Apple ID certificates have no .p12: CertificateSyncService mirrors a DER
        // and the keychain key tag instead, and the shim resolves the pair itself.
        if let der: Data = Self.engineValue("LCCertificateDER", as: Data.self), !der.isEmpty,
           let tag: Data = Self.engineValue("LCCertificateKeyTag", as: Data.self), !tag.isEmpty {
            return CertificateMaterial(p12: nil, password: "")
        }
        return nil
    }

    /// Asks the shim to unlock the mirrored certificate. Synchronous on purpose: it is
    /// called from `isReady`, which SwiftUI reads while building a view, and
    /// `+checkCert:pass:completionHandler:` returns its result directly — the completion
    /// handler is an asynchronously dispatched duplicate, so it is deliberately not used
    /// here (reading a value the handler sets would race with the return).
    func certificateStatus() -> CertificateStatus {
        guard let material = certificateMaterial() else {
            return CertificateStatus(
                isUsable: false,
                reason: "No certificate is available to the signing engine yet. Import one in Certificates first."
            )
        }
        // nil cert/pass on the Apple ID path: the shim falls back to the DER +
        // keychain key tag, exactly as it does during signing.
        let code = engine.checkCertificate(material.p12, password: material.password)
        if code == 0 {
            return CertificateStatus(isUsable: true, reason: "Certificate unlocked.")
        }
        return CertificateStatus(
            isUsable: false,
            reason: "The certificate could not be unlocked (the engine returned \(code)). "
                + "It may have expired, or its password may have changed."
        )
    }
}

enum SigningUnavailable: LocalizedError {
    /// A sign request arrived while the single engine instance was occupied.
    case alreadySigning
    /// The engine is linked but there is no unlocked certificate.
    case noCertificate(String)
    /// The engine ran and failed; the message comes from the C core.
    case engineFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadySigning:
            return "A signing job is already running. Wait for it to finish before starting another."
        case .noCertificate(let reason):
            return reason
        case .engineFailed(let reason):
            return "Signing failed: \(reason)"
        }
    }
}
