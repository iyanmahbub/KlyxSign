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
//  .p12 *blob* in the shared UserDefaults suite and hands it to the signer
//  (LCUtils.m -> ZSigner). Writing a raw PKCS#12 into SecItem would not be usable by
//  that path, and `keychain-access-groups` is about entitlement-scoped keychain
//  sharing, which is a separate concern. So "sync into KlyxSandbox storage" is
//  implemented as: mirror the current certificate blob + password into the shared
//  suite the engines read. That is the mechanism that actually exists.
//

import Foundation
import Combine

@MainActor
final class CertificateSyncService: ObservableObject {
    static let shared = CertificateSyncService()

    /// Shared suite the KlyxSandbox engines read.
    private static let engineDefaults = UserDefaults(suiteName: Klyx.appGroupID)
    private static let dataKey = "LCCertificateData"
    private static let passwordKey = "LCCertificatePassword"

    @Published private(set) var lastSyncedID: UUID?
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastError: String?

    private var certificateChanges: AnyCancellable?

    private init() {}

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
        // Reuse KlyxSignerUI's own resolution (file + Keychain password).
        guard let files = state.certificateFiles(cert) else {
            clear()
            lastError = "The .p12 for \(cert.nickname) is missing or unreadable."
            return false
        }

        guard let defaults = UserDefaults(suiteName: Klyx.appGroupID) else {
            clear()
            lastError = "The app group \(Klyx.appGroupID) is not available. Check Config/KlyxSign.entitlements."
            return false
        }

        defaults.set(files.p12, forKey: Self.dataKey)
        defaults.set(files.password, forKey: Self.passwordKey)

        // LCUtils.m falls back to standard defaults if the suite is missing, so mirror
        // there too; this keeps a JIT-less run working if the group is not provisioned.
        UserDefaults.standard.set(files.p12, forKey: Self.dataKey)
        UserDefaults.standard.set(files.password, forKey: Self.passwordKey)

        lastSyncedID = cert.id
        lastSyncDate = Date()
        lastError = nil
        return true
    }

    /// Removes the mirror when the last certificate is deleted.
    func clear() {
        Self.engineDefaults?.removeObject(forKey: Self.dataKey)
        Self.engineDefaults?.removeObject(forKey: Self.passwordKey)
        UserDefaults.standard.removeObject(forKey: Self.dataKey)
        UserDefaults.standard.removeObject(forKey: Self.passwordKey)
        lastSyncedID = nil
    }

    /// True when the engines already hold this certificate.
    func isSynced(_ cert: StoredCertificate) -> Bool {
        lastSyncedID == cert.id
    }

    /// Whether the engines can currently sign at all.
    var enginesHaveCertificate: Bool {
        (Self.engineDefaults?.data(forKey: Self.dataKey) ?? UserDefaults.standard.data(forKey: Self.dataKey)) != nil
    }
}
