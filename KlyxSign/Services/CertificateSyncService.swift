//
//  CertificateSyncService.swift
//  KlyxSign
//
//  Keeps the signing certificate that KlyxSignerUI manages in sync with the copy
//  that KlyxSandbox reads.
//
//  WHERE THE TWO SIDES ACTUALLY LIVE (verified in source)
//  -----------------------------------------------------
//  Read side — KlyxSandbox:
//    Engines/KlyxSandbox/LiveContainerSwiftUI/Utilities/LCUtils.m
//      + (NSData *)certificateData  =>  [[NSUserDefaults alloc] initWithSuiteName:appGroupID]
//                                        objectForKey:@"LCCertificateData"]
//    Engines/KlyxSandbox/LiveContainer/LCSharedUtils.m
//      + (NSString *)certificatePassword => suite "LCCertificatePassword"
//    The app-group id comes from +[LCSharedUtils appGroupID], which probes a list of
//    group names. KlyxSign provisions group.com.klyxsign.app and passes it in
//    Config/KlyxSign.entitlements, so we write to that suite directly.
//
//  Write side — KlyxSignerUI:
//    Engines/KlyxSignerUI/Sources/AppState.swift
//      addCertificate(...) stores <id>/cert.p12 on disk and the password via
//      `Keychain.set(password, for: "p12.<id>")`.
//    `certificateFiles(_:)` reads it back. We reuse that method rather than
//    reimplementing the Keychain lookup, so there is exactly one source of truth.
//
//  WHAT "JIT-less keychain storage" HERE DOES *NOT* MEAN
//  ----------------------------------------------------
//  KlyxSandbox does not build a certificate into the app's keychain. It keeps the
//  .p12 *blob* in the shared app-group UserDefaults suite and hands it to the signer
//  (LCUtils.m -> ZSigner). The app now avoids duplicating the blob/password into the
//  standard defaults domain. The sandbox reader still accepts legacy standard-defaults
//  values, but new writes require the app group and remove stale legacy copies. This is
//  still not Keychain-only storage.
//

import Combine
import Foundation
import KlyxShared

@MainActor
final class CertificateSyncService: ObservableObject {
    static let shared = CertificateSyncService()

    /// Values written here are read by the KlyxSandbox engines.
    private let engineDefaults: UserDefaults?
    private let standardDefaults: UserDefaults
    private static let dataKey = "LCCertificateData"
    private static let passwordKey = "LCCertificatePassword"
    private static let appleCertificateKey = "LCCertificateDER"
    private static let appleKeyTagKey = "LCCertificateKeyTag"

    enum Material {
        case p12(data: Data, password: String)
        case appleID(der: Data, keyTag: Data)
    }

    @Published private(set) var lastSyncedID: UUID?
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastError: String?

    private var certificateChanges: AnyCancellable?

    init(engineDefaults: UserDefaults? = UserDefaults(suiteName: Klyx.appGroupID),
         standardDefaults: UserDefaults = .standard) {
        self.engineDefaults = engineDefaults
        self.standardDefaults = standardDefaults
    }

    /// Observe imports and removals after the signer has finished updating its state.
    func observe(_ state: AppState) {
        guard certificateChanges == nil else { return }
        certificateChanges = state.$certificates
            .combineLatest(state.$settings)
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak state] _, _ in
                Task { @MainActor in
                    guard let self, let state else { return }
                    self.syncCurrentCertificate(from: state)
                }
            }
    }

    /// Mirrors the certificate that KlyxSignerUI currently has selected.
    /// Returns true when the engines now hold a certificate.
    @discardableResult
    func syncCurrentCertificate(from state: AppState) -> Bool {
        // Respect the signer's selected identity; never silently mirror another one.
        guard let id = state.settings.selectedCertificate,
              let cert = state.certificates.first(where: { $0.id == id && !$0.isExpired }) else {
            clear()
            return false
        }
        return sync(cert, state: state)
    }

    @discardableResult
    func sync(_ cert: StoredCertificate, state: AppState) -> Bool {
        guard engineDefaults != nil else {
            clear()
            lastError = "The app group \(Klyx.appGroupID) is not available. Check Config/KlyxSign.entitlements."
            return false
        }

        let material: Material
        if cert.fromAppleID {
            // Apple ID credentials are a DER certificate plus a keychain tag, not a
            // PKCS#12. Resolve through AppState first so missing files/keys fail closed.
            guard let identity = try? state.identity(for: cert) else {
                return sync(material: nil, certificateID: cert.id,
                            unavailableMessage: "The Apple ID certificate or its private key is unavailable.")
            }
            material = .appleID(der: identity.certificate, keyTag: AppleAccount.keyTag(cert.id))
        } else {
            // Reuse KlyxSignerUI's own file + Keychain-password resolution.
            guard let files = state.certificateFiles(cert) else {
                return sync(material: nil, certificateID: cert.id,
                            unavailableMessage: "The .p12 for \(cert.nickname) is missing or unreadable.")
            }
            material = .p12(data: files.p12, password: files.password)
        }

        return sync(material: material, certificateID: cert.id)
    }

    /// Writes already-resolved engine material. Kept injectable so suite isolation and
    /// both certificate formats can be tested without creating Keychain identities.
    @discardableResult
    func sync(material: Material?, certificateID: UUID,
              unavailableMessage: String = "Certificate material is unavailable.") -> Bool {
        guard let defaults = engineDefaults else {
            clear()
            lastError = "The app group \(Klyx.appGroupID) is not available. Check Config/KlyxSign.entitlements."
            return false
        }
        guard let material else {
            clear()
            lastError = unavailableMessage
            return false
        }

        switch material {
        case let .p12(data, password):
            guard !data.isEmpty else {
                clear()
                lastError = "The .p12 certificate is empty."
                return false
            }
            defaults.set(data, forKey: Self.dataKey)
            defaults.set(password, forKey: Self.passwordKey)
            defaults.removeObject(forKey: Self.appleCertificateKey)
            defaults.removeObject(forKey: Self.appleKeyTagKey)
        case let .appleID(der, keyTag):
            guard !der.isEmpty, !keyTag.isEmpty else {
                clear()
                lastError = "The Apple ID certificate or its key tag is empty."
                return false
            }
            defaults.set(der, forKey: Self.appleCertificateKey)
            defaults.set(keyTag, forKey: Self.appleKeyTagKey)
            defaults.removeObject(forKey: Self.dataKey)
            defaults.removeObject(forKey: Self.passwordKey)
        }

        // Do not duplicate secret material into the standard defaults domain. Remove
        // old compatibility copies so a stale identity cannot shadow this selection.
        Self.removeCertificateMaterial(from: standardDefaults)

        lastSyncedID = certificateID
        lastSyncDate = Date()
        lastError = nil
        return true
    }

    private static func removeCertificateMaterial(from defaults: UserDefaults) {
        for key in [dataKey, passwordKey, appleCertificateKey, appleKeyTagKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Removes the mirror when the last certificate is deleted or cannot be resolved.
    func clear() {
        if let defaults = engineDefaults { Self.removeCertificateMaterial(from: defaults) }
        Self.removeCertificateMaterial(from: standardDefaults)
        lastSyncedID = nil
        lastSyncDate = nil
        lastError = nil
    }

    /// True when the engines already hold this certificate.
    func isSynced(_ cert: StoredCertificate) -> Bool {
        lastSyncedID == cert.id
    }

    /// Whether the engines can currently sign at all.
    var enginesHaveCertificate: Bool {
        guard let defaults = engineDefaults else { return false }
        let hasP12 = defaults.data(forKey: Self.dataKey)?.isEmpty == false
        let hasAppleID = defaults.data(forKey: Self.appleCertificateKey)?.isEmpty == false
            && defaults.data(forKey: Self.appleKeyTagKey)?.isEmpty == false
        return hasP12 || hasAppleID
    }
}
