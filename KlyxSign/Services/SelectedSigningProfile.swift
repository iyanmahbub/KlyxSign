import Foundation
import KlyxShared
import Security

/// What this single-profile signer will actually use. The sandbox compatibility
/// shim still has its own readers; routed IPA signing never reads that mirror.
struct ArchiveSigningContext {
    let certificate: StoredCertificate
    let identity: KlyxSigningIdentity
    let profile: Data
    let bundleID: String
    let localProvision: Bool
    let validUntil: Date
    let compression: Int32
}

/// Local compatibility checks, not CMS trust validation or a promise iOS will install.
struct ProfileTarget {
    let bundleID: String
    let udid: String
    let needsPush: Bool
    var requestedAppGroups: [String] = []
    var stripAppGroups: Bool = false

    func validate(profile: [String: Any], leaf: Data, team: String, now: Date = Date()) throws {
        guard BundleIdentifierRules.isValid(bundleID) else {
            throw KlyxSignError("Invalid application bundle identifier. Use at least two dot-separated components with letters, numbers or hyphens.")
        }
        guard let created = profile["CreationDate"] as? Date, created <= now,
              let expires = profile["ExpirationDate"] as? Date, now < expires else {
            throw KlyxSignError("The provisioning profile is not currently valid.")
        }
        guard !team.isEmpty, (profile["TeamIdentifier"] as? [String])?.first == team else {
            throw KlyxSignError("The provisioning profile does not authorize the selected signing team.")
        }
        let profileCertificates = (profile["DeveloperCertificates"] as? [Data]) ?? []
        guard profileCertificates.contains(leaf) else {
            throw KlyxSignError(IdentityParser.profileCertificateMismatchMessage(
                leaf: leaf,
                profileCertificates: profileCertificates
            ))
        }
        guard let ents = profile["Entitlements"] as? [String: Any],
              let appID = ents["application-identifier"] as? String,
              Self.matches(pattern: appID, identifier: team + "." + bundleID) else {
            throw KlyxSignError("The profile does not authorize bundle ID \(bundleID). Select a matching profile.")
        }
        if let entitlementTeam = ents["com.apple.developer.team-identifier"] as? String, entitlementTeam != team {
            throw KlyxSignError("The profile entitlements belong to a different team.")
        }
        if needsPush && !["development", "production"].contains(ents["aps-environment"] as? String ?? "") {
            throw KlyxSignError("The app declares remote notifications, but the profile does not authorize push.")
        }
        if profile["ProvisionsAllDevices"] as? Bool != true {
            guard !udid.isEmpty, let devices = profile["ProvisionedDevices"] as? [String],
                  devices.contains(where: { $0.caseInsensitiveCompare(udid) == .orderedSame }) else {
                throw KlyxSignError("Set the target UDID in Certificates and select a device profile that includes it.")
            }
        }
        if !stripAppGroups && !requestedAppGroups.isEmpty {
            let granted = (ents["com.apple.security.application-groups"] as? [String]) ?? []
            let missing = requestedAppGroups
                .filter { !IPAPreflightService.appGroupMatches(requested: $0, granted: granted) }
                .sorted()
            if !missing.isEmpty {
                throw SigningRecoveryError.missingAppGroups(missing)
            }
        }
    }

    static func matches(pattern: String, identifier: String) -> Bool {
        guard pattern.contains("*") else { return pattern == identifier }
        guard pattern.hasSuffix(".*"), !pattern.dropLast().contains("*") else { return false }
        return identifier.hasPrefix(String(pattern.dropLast())) && identifier.count >= pattern.count
    }
}

@MainActor
struct SelectedSigningProfile {
    private var state: AppState { AppState.shared }
    var selected: StoredCertificate? {
        guard let id = state.settings.selectedCertificate else { return nil }
        return state.certificates.first { $0.id == id && !$0.isExpired && $0.ocsp != .revoked }
    }

    func resolve(request: ArchiveSignRequest,
                 app: InstallPlan,
                 declaredAppGroups: [String] = []) async throws -> ArchiveSigningContext {
        guard let cert = selected, cert.id == request.certificateID else {
            throw KlyxSignError("Select a current certificate and profile in Certificates, then try again.")
        }
        let settings = state.settings
        guard (0...9).contains(settings.compressionLevel) else { throw KlyxSignError("Invalid compression level.") }
        let requestedBundleID: String = {
            if let custom = request.customBundleID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                return custom
            }
            return app.bundleID
        }()
        let profile: Data
        let bundleID: String
        let identity: KlyxSigningIdentity
        if cert.fromAppleID {
            let legacy = try state.identity(for: cert)
            let metadata = try X509CertificateInspector.parseMetadata(from: legacy.certificate)
            identity = KlyxSigningIdentity(
                certificateDER: legacy.certificate,
                certificateChainDER: legacy.chain,
                privateKey: legacy.key,
                customSignBlock: nil,
                metadata: metadata
            )
            (profile, bundleID) = try await AppleAccount.profile(for: cert, bundleID: requestedBundleID,
                                                                 name: app.displayName, anisetteURL: settings.anisetteURL)
        } else {
            guard let files = state.certificateFiles(cert) else { throw KlyxSignError("The selected certificate, profile or Keychain password is unavailable.") }
            identity = try IdentityParser.importPKCS12(data: files.p12, password: files.password)
            profile = files.profile
            bundleID = requestedBundleID // Never silently change an ID to fit an unrelated explicit profile.
        }
        guard selected?.id == cert.id else { throw KlyxSignError("The selected certificate changed during preparation.") }
        guard identity.metadata.notBefore <= Date(), Date() < identity.metadata.notAfter else { throw KlyxSignError("The certificate is not currently valid.") }
        guard let secKey = identity.privateKey,
              let certificate = SecCertificateCreateWithData(nil, identity.certificateDER as CFData),
              let certKey = SecCertificateCopyKey(certificate), let publicKey = SecKeyCopyPublicKey(secKey),
              let expected = SecKeyCopyExternalRepresentation(certKey, nil) as Data?,
              let actual = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?, actual == expected,
              SecKeyIsAlgorithmSupported(secKey, .sign, .rsaSignatureMessagePKCS1v15SHA256) else {
            throw KlyxSignError("This signer needs a matching RSA private key and leaf certificate.")
        }
        guard let plist = IdentityParser.profilePlist(profile), let expiry = plist["ExpirationDate"] as? Date else { throw KlyxSignError("Cannot read the selected provisioning profile.") }
        let target = ProfileTarget(
            bundleID: bundleID,
            udid: settings.udid.trimmingCharacters(in: .whitespacesAndNewlines),
            needsPush: app.hasPush,
            requestedAppGroups: declaredAppGroups,
            stripAppGroups: request.overrides.stripAppGroups
        )
        try target.validate(profile: plist, leaf: identity.certificateDER, team: identity.teamID)
        guard bundleID.caseInsensitiveCompare(Bundle.main.bundleIdentifier ?? "") != .orderedSame else { throw KlyxSignError("Unsupported target bundle identifier.") }
        return ArchiveSigningContext(certificate: cert, identity: identity, profile: profile, bundleID: bundleID,
                                     localProvision: plist["LocalProvision"] as? Bool == true, validUntil: min(expiry, identity.metadata.notAfter),
                                     compression: Int32(settings.compressionLevel))
    }
}
