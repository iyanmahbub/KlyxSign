//
//  CertificateSyncService.swift
//  KlyxSign
//
//  Keeps the selected signing identity available to the embedded engines without
//  copying private credential material into UserDefaults. One binary property-list
//  record lives in a generic-password Keychain item protected with
//  kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly. Legacy defaults copies are
//  removed on every sync and clear.
//
//  The signer remains the source of truth: KlyxSignerUI resolves the selected
//  certificate/profile and its password, then this adapter serializes only the
//  material that the embedded Objective-C signing shim needs.
//

import Combine
import Foundation
import KlyxShared
import Security

protocol EngineCredentialMaterialStore: AnyObject {
    func load() throws -> Data?
    func store(_ data: Data) throws
    func clear() throws
}

/// Device-bound Keychain storage shared by the host and its in-process signer shim.
/// `ThisDeviceOnly` prevents migration of the private identity to another device.
final class DeviceOnlyEngineCredentialMaterialStore: EngineCredentialMaterialStore {
    private static let service = "com.klyxsign.engine-credentials"
    private static let account = "active-material"

    func load() throws -> Data? {
        var query = itemQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw storageError(status)
        }
        return data
    }

    func store(_ data: Data) throws {
        let query = itemQuery()
        let updateFields: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, updateFields as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(query as CFDictionary, updateFields as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw storageError(status) }
        guard try load() == data else {
            throw NSError(domain: "KlyxSign.EngineCredentialKeychain",
                          code: Int(errSecDecode),
                          userInfo: [NSLocalizedDescriptionKey: "Keychain read-back did not match the saved identity."])
        }
    }

    func clear() throws {
        let status = SecItemDelete(itemQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw storageError(status)
        }
    }

    private func itemQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account
        ]
    }

    private func storageError(_ status: OSStatus) -> NSError {
        NSError(domain: "KlyxSign.EngineCredentialKeychain",
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Secure credential storage failed (Keychain status \(status))."])
    }
}

@MainActor
final class CertificateSyncService: ObservableObject {
    static let shared = CertificateSyncService()

    /// Read only to remove pre-Keychain copies left by older versions.
    private let engineDefaults: UserDefaults?
    private let standardDefaults: UserDefaults
    private let materialStore: EngineCredentialMaterialStore
    private static let dataKey = "LCCertificateData"
    private static let passwordKey = "LCCertificatePassword"
    private static let appleCertificateKey = "LCCertificateDER"
    private static let appleKeyTagKey = "LCCertificateKeyTag"
    private static let recordVersionKey = "formatVersion"
    private static let recordVersion = 1

    enum Material {
        case p12(data: Data, password: String)
        case appleID(der: Data, keyTag: Data)
    }

    @Published private(set) var lastSyncedID: UUID?
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var lastError: String?

    private var certificateChanges: AnyCancellable?

    init(engineDefaults: UserDefaults? = UserDefaults(suiteName: Klyx.appGroupID),
         standardDefaults: UserDefaults = .standard,
         materialStore: EngineCredentialMaterialStore = DeviceOnlyEngineCredentialMaterialStore()) {
        self.engineDefaults = engineDefaults
        self.standardDefaults = standardDefaults
        self.materialStore = materialStore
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

    /// Saves already-resolved engine material in one Keychain item. Injection keeps
    /// suite cleanup and read-back behavior testable without creating real identities.
    @discardableResult
    func sync(material: Material?, certificateID: UUID,
              unavailableMessage: String = "Certificate material is unavailable.") -> Bool {
        guard let material else {
            clear()
            lastError = unavailableMessage
            return false
        }

        let record: [String: Any]
        switch material {
        case let .p12(data, password):
            guard !data.isEmpty else {
                clear()
                lastError = "The .p12 certificate is empty."
                return false
            }
            record = [
                Self.recordVersionKey: Self.recordVersion,
                Self.dataKey: data,
                Self.passwordKey: password
            ]
        case let .appleID(der, keyTag):
            guard !der.isEmpty, !keyTag.isEmpty else {
                clear()
                lastError = "The Apple ID certificate or its key tag is empty."
                return false
            }
            record = [
                Self.recordVersionKey: Self.recordVersion,
                Self.appleCertificateKey: der,
                Self.appleKeyTagKey: keyTag
            ]
        }

        do {
            let encoded = try PropertyListSerialization.data(fromPropertyList: record,
                                                             format: .binary,
                                                             options: 0)
            try materialStore.store(encoded)
        } catch {
            // Do not report success or leave an old defaults mirror available as a
            // fallback. A failed Keychain write must fail closed for this selection.
            try? materialStore.clear()
            Self.removeCertificateMaterial(from: engineDefaults)
            Self.removeCertificateMaterial(from: standardDefaults)
            lastSyncedID = nil
            lastSyncDate = nil
            lastError = "Could not securely store the signing identity: \(error.localizedDescription)"
            return false
        }

        // Remove any secret material written by pre-Keychain builds. UserDefaults is
        // never the live source of truth, including when the app-group suite is absent.
        Self.removeCertificateMaterial(from: engineDefaults)
        Self.removeCertificateMaterial(from: standardDefaults)

        lastSyncedID = certificateID
        lastSyncDate = Date()
        lastError = nil
        return true
    }

    private static func removeCertificateMaterial(from defaults: UserDefaults?) {
        guard let defaults else { return }
        for key in [dataKey, passwordKey, appleCertificateKey, appleKeyTagKey] {
            defaults.removeObject(forKey: key)
        }
    }

    /// Removes the mirror when the last certificate is deleted or cannot be resolved.
    func clear() {
        try? materialStore.clear()
        Self.removeCertificateMaterial(from: engineDefaults)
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
        let data: Data
        do {
            guard let stored = try materialStore.load() else { return false }
            data = stored
        } catch {
            return false
        }
        guard let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let record = object as? [String: Any],
              record[Self.recordVersionKey] as? Int == Self.recordVersion else { return false }
        let hasP12 = (record[Self.dataKey] as? Data)?.isEmpty == false
        let hasAppleID = (record[Self.appleCertificateKey] as? Data)?.isEmpty == false
            && (record[Self.appleKeyTagKey] as? Data)?.isEmpty == false
        return hasP12 || hasAppleID
    }
}
