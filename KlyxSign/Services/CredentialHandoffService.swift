//
//  CredentialHandoffService.swift
//  KlyxSign
//
//  Adapter for user-selected signing credentials and an optional pairing record. Files are
//  read only while the document picker grants access; identity storage and pairing import
//  stay in the existing signer and device-link adapters.
//

import Foundation
import KlyxShared

struct CredentialIdentityFingerprint: Equatable {
    var certificateDER: Data
    var profile: ProfileDetails
}

@MainActor
final class CredentialHandoffService: CredentialHandoffPort {

    private let state: AppState

    init(state: AppState = .shared) {
        self.state = state
    }

    static func isDuplicate(candidate: CredentialIdentityFingerprint,
                            existing: [CredentialIdentityFingerprint]) -> Bool {
        existing.contains(candidate)
    }

    func importCredentials(_ request: CredentialHandoffRequest) async throws -> CredentialHandoffReport {
        let p12Extension = request.pkcs12URL.pathExtension.lowercased()
        guard p12Extension == "p12" || p12Extension == "pfx" else {
            throw PortError.invalidCredentialHandoff("Choose a .p12 or .pfx private-key export.")
        }
        guard request.provisioningProfileURL.pathExtension.lowercased() == "mobileprovision" else {
            throw PortError.invalidCredentialHandoff("Choose the matching .mobileprovision file.")
        }

        let p12 = try read(request.pkcs12URL, maximumBytes: 16 * 1_024 * 1_024)
        let profile = try read(request.provisioningProfileURL, maximumBytes: 8 * 1_024 * 1_024)
        guard !p12.isEmpty, !profile.isEmpty else {
            throw PortError.invalidCredentialHandoff("The selected credential files are empty.")
        }

        // Validate the pair before duplicate detection: a valid profile for some
        // other key must never be treated as a successful no-op just because this
        // certificate already exists locally.
        let identity = try SayoCore.importP12(p12, password: request.password)
        guard let profileDetails = SayoCore.profileDetails(profile) else {
            throw PortError.invalidCredentialHandoff("The selected provisioning profile is invalid.")
        }
        guard SayoCore.profileCertificates(profile).contains(identity.certificate) else {
            throw PortError.invalidCredentialHandoff("This provisioning profile was not made for the selected certificate.")
        }

        let existingIdentities = state.certificates.compactMap { stored -> CredentialIdentityFingerprint? in
            guard let existingIdentity = try? state.identity(for: stored) else { return nil }
            return CredentialIdentityFingerprint(certificateDER: existingIdentity.certificate,
                                                 profile: stored.profile)
        }
        var wasDuplicate = Self.isDuplicate(
            candidate: CredentialIdentityFingerprint(certificateDER: identity.certificate,
                                                     profile: profileDetails),
            existing: existingIdentities
        )
        let duplicate = wasDuplicate ? state.certificates.first { stored in
            stored.profile == profileDetails
                && (try? state.identity(for: stored).certificate) == identity.certificate
        } : nil

        let certificate: StoredCertificate
        if let duplicate {
            certificate = duplicate
        } else {
            let nickname = request.nickname.trimmingCharacters(in: .whitespacesAndNewlines)
            certificate = try state.addCertificate(
                p12: p12,
                profile: profile,
                password: request.password,
                nickname: nickname.isEmpty ? "KlyxSign Imported Identity" : nickname
            )
            wasDuplicate = false
        }

        var pairingImported = false
        var pairingWarning: String?
        if let pairingRecordURL = request.pairingRecordURL {
            if DeviceLink.isPaired {
                // DeviceLink's upstream adapter replaces an existing RPPairing file.
                // Preserve it unless the user first removes it in Installing settings.
                pairingWarning = "The certificate was imported. An existing pairing record was preserved; remove it in Settings → Installing before importing another."
            } else {
                do {
                    let scoped = pairingRecordURL.startAccessingSecurityScopedResource()
                    defer {
                        if scoped { pairingRecordURL.stopAccessingSecurityScopedResource() }
                    }
                    try validateFile(pairingRecordURL, maximumBytes: 2 * 1_024 * 1_024)
                    try DeviceLink.importPairing(pairingRecordURL)
                    pairingImported = true
                } catch {
                    // Credential import has already succeeded; report the partial result
                    // rather than hiding the newly-added signing identity behind an error.
                    pairingWarning = "The certificate was imported, but the pairing record was not: \(error.localizedDescription)"
                }
            }
        }

        return CredentialHandoffReport(certificateNickname: certificate.nickname,
                                       certificateExpiresAt: certificate.expires,
                                       pairingImported: pairingImported,
                                       pairingWarning: pairingWarning,
                                       wasDuplicate: wasDuplicate)
    }

    private func read(_ url: URL, maximumBytes: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        try validateFile(url, maximumBytes: maximumBytes)
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        guard data.count <= maximumBytes else {
            throw PortError.invalidCredentialHandoff("The selected credential file exceeds the safe import size limit.")
        }
        return data
    }

    private func validateFile(_ url: URL, maximumBytes: Int) throws {
        guard url.isFileURL else {
            throw PortError.invalidCredentialHandoff("Choose credential files from Files or another file provider.")
        }
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let fileSize = values.fileSize, fileSize > 0, fileSize <= maximumBytes else {
            throw PortError.invalidCredentialHandoff("The selected credential file is empty or exceeds the safe import size limit.")
        }
    }
}
