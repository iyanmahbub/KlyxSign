//
//  AppleAccount.swift
//  KlyxSign/Services/AppleID
//
//  Clean-room Apple Developer Services coordinator:
//    1. Anisette v3 header + `/v3/client_info` alignment
//    2. GrandSlam SRP-6a (`KlyxSRP6a`) + 2FA (`GrandSlamTwoFactorProtocol`)
//    3. Enrollment & per-app profile provisioning via `AppleDeveloperPortalClient`
//

import Foundation
import KlyxShared
import Security

enum AppleAccount {

    static let gsaEndpoint = URL(string: "https://gsa.apple.com/grandslam/GsService2")

    struct SessionCredentials: Codable, Sendable {
        var dsid: String
        var idmsToken: String
        var xcodeToken: String
        var teamID: String
        var teamName: String
        var clientInfo: String
        var userAgent: String
    }

    struct AnisetteBundle: Sendable {
        var headers: [String: String]
        var clientInfo: String
        var userAgent: String
    }

    static func keyTag(_ id: UUID) -> Data {
        Data("com.klyxsign.appleid.\(id.uuidString)".utf8)
    }

    static func storePrivateKey(_ pkcs1Data: Data, for id: UUID) {
        Keychain.setData(pkcs1Data, for: "appleid.key.\(id.uuidString)")
    }

    static func loadStoredPrivateKey(for id: UUID) throws -> SecKey {
        guard let raw = Keychain.getData("appleid.key.\(id.uuidString)"), !raw.isEmpty else {
            throw SayoError("Apple ID private key is unavailable in Keychain.")
        }
        return try AppleCSRBuilder.restoreRSAPrivateKey(from: raw)
    }

    static func deleteStoredPrivateKey(for id: UUID) {
        Keychain.delete("appleid.key.\(id.uuidString)")
        Keychain.delete("appleid.session.\(id.uuidString)")
    }

    static func saveSession(_ session: SessionCredentials, for id: UUID) {
        if let encoded = try? JSONEncoder().encode(session) {
            Keychain.setData(encoded, for: "appleid.session.\(id.uuidString)")
        }
    }

    static func loadSession(for id: UUID) throws -> SessionCredentials {
        guard let data = Keychain.getData("appleid.session.\(id.uuidString)"),
              let session = try? JSONDecoder().decode(SessionCredentials.self, from: data) else {
            throw SayoError("Apple ID session expired. Sign in again in Certificates to refresh.")
        }
        return session
    }

    // MARK: - Profile Provisioning

    static func profile(for cert: StoredCertificate,
                        bundleID: String,
                        name: String,
                        anisetteURL: String) async throws -> (Data, String) {
        let session = try loadSession(for: cert.id)
        let anisette = try await fetchAnisetteHeaders(baseURLString: anisetteURL)
        let udid = await MainActor.run {
            AppState.shared.settings.udid.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !udid.isEmpty else {
            throw SayoError("Target device UDID is empty. Set your device UDID in Settings → Signing first.")
        }

        try await AppleDeveloperPortalClient.ensureDeviceRegistered(
            udid: udid,
            session: session,
            anisetteHeaders: anisette.headers
        )
        let suffix = session.teamID.lowercased()
        let effectiveBundleID = bundleID.lowercased().hasSuffix(".\(suffix)")
            ? bundleID
            : "\(bundleID).\(suffix)"
        let appIDRecord = try await AppleDeveloperPortalClient.ensureAppID(
            bundleID: effectiveBundleID,
            displayName: name,
            session: session,
            anisetteHeaders: anisette.headers
        )
        let profileData = try await AppleDeveloperPortalClient.downloadProvisioningProfile(
            appIDId: appIDRecord,
            session: session,
            anisetteHeaders: anisette.headers
        )
        return (profileData, effectiveBundleID)
    }

    // MARK: - Full Apple ID Enrollment

    @MainActor
    // swiftlint:disable:next function_parameter_count
    static func enroll(
        email: String,
        password: String,
        udid: String,
        anisetteURL: String,
        conflictPolicy: CertificateConflictPolicy?,
        state: AppState,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String
    ) async throws -> StoredCertificate {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEmail.isEmpty, !password.isEmpty else {
            throw SayoError("Enter both your Apple ID email and password.")
        }

        let anisette = try await fetchAnisetteHeaders(baseURLString: anisetteURL)
        let session = try await authenticateGrandSlam(
            email: trimmedEmail,
            password: password,
            anisette: anisette,
            twoFactorProvider: twoFactorProvider
        )

        if let reused = try await resolveExistingCertificateConflicts(
            session: session,
            anisetteHeaders: anisette.headers,
            conflictPolicy: conflictPolicy,
            state: state
        ) {
            return reused
        }

        let (privateKey, pkcs1Data) = try AppleCSRBuilder.generateRSA2048PrivateKey()
        let csrPEM = try AppleCSRBuilder.buildPEMSigningRequest(
            privateKey: privateKey,
            commonName: "KlyxSign Development",
            email: trimmedEmail
        )
        let issuedCertDER = try await AppleDeveloperPortalClient.submitDevelopmentCSR(
            csrPEM: csrPEM,
            session: session,
            anisetteHeaders: anisette.headers
        )
        let meta = try X509CertificateInspector.parseMetadata(from: issuedCertDER)

        var registeredDevices: [String] = []
        let trimmedUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedUDID.isEmpty {
            try? await AppleDeveloperPortalClient.ensureDeviceRegistered(
                udid: trimmedUDID,
                session: session,
                anisetteHeaders: anisette.headers
            )
            registeredDevices = [trimmedUDID]
        }

        let certID = UUID()
        storePrivateKey(pkcs1Data, for: certID)
        saveSession(session, for: certID)

        let stored = buildEnrolledCertificate(
            certID: certID,
            email: trimmedEmail,
            session: session,
            meta: meta,
            registeredDevices: registeredDevices
        )
        try state.registerAppleIDCertificate(stored, certificateDER: issuedCertDER, chainDERs: [])
        return stored
    }

    @MainActor
    private static func resolveExistingCertificateConflicts(
        session: SessionCredentials,
        anisetteHeaders: [String: String],
        conflictPolicy: CertificateConflictPolicy?,
        state: AppState
    ) async throws -> StoredCertificate? {
        let existingRemote = try await AppleDeveloperPortalClient.listDevelopmentCertificates(
            session: session,
            anisetteHeaders: anisetteHeaders
        )
        guard !existingRemote.isEmpty else { return nil }

        let localSummaries = state.certificates.map { stored -> LocalSigningIdentitySummary in
            LocalSigningIdentitySummary(
                certificateID: stored.id,
                serialNumber: stored.details.serial,
                expiresAt: stored.expires,
                hasPrivateKey: (try? state.identity(for: stored)) != nil
            )
        }
        let context = CertificateConflictContext(
            activeCertificates: existingRemote.map(\.summary),
            localIdentities: localSummaries
        )
        let policyAdapter = state.appleAccountPort ?? AppleAccountEnrollmentService()
        let resolution = try policyAdapter.resolveCertificateConflict(context, policy: conflictPolicy)
        switch resolution {
        case .reuseExisting(let certID):
            if let reused = state.certificates.first(where: { $0.id == certID }) {
                saveSession(session, for: reused.id)
                state.settings.selectedCertificate = reused.id
                return reused
            }
        case .allowReplacement:
            for remote in existingRemote {
                try await AppleDeveloperPortalClient.revokeDevelopmentCertificate(
                    serialNumber: remote.summary.serialNumber,
                    session: session,
                    anisetteHeaders: anisetteHeaders
                )
            }
        case .proceed:
            break
        }
        return nil
    }

    private static func buildEnrolledCertificate(
        certID: UUID,
        email: String,
        session: SessionCredentials,
        meta: ParsedX509Metadata,
        registeredDevices: [String]
    ) -> StoredCertificate {
        StoredCertificate(
            id: certID,
            nickname: "Apple ID (\(email))",
            added: Date(),
            fromAppleID: true,
            appleEmail: email,
            details: CertDetails(
                commonName: meta.subjectCommonName,
                organization: meta.subjectOrganization.isEmpty ? session.teamName : meta.subjectOrganization,
                team: session.teamID,
                serial: meta.serialHex,
                notBefore: meta.notBefore,
                notAfter: meta.notAfter
            ),
            profile: ProfileInfo(
                name: "\(session.teamName) Wildcard",
                teamName: session.teamName,
                teamID: session.teamID,
                appID: "\(session.teamID).*",
                uuid: certID.uuidString,
                expiration: Calendar.current.date(byAdding: .day, value: 7, to: Date()) ?? meta.notAfter,
                devices: registeredDevices,
                provisionsAllDevices: false,
                localProvision: true
            )
        )
    }

    static func verifyTwoFactor(
        kind: SecondFactor,
        dsid: String,
        idmsToken: String,
        anisette: AnisetteBundle,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String
    ) async throws {
        let authToken = Data("\(dsid):\(idmsToken)".utf8).base64EncodedString()
        var headers = anisette.headers
        headers["X-Apple-Identity-Token"] = authToken
        headers["Accept"] = "application/json"
        headers["Content-Type"] = "application/json"

        if let reqURL = URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .requestCode)) {
            var request = URLRequest(url: reqURL, timeoutInterval: 15)
            request.httpMethod = GrandSlamTwoFactorProtocol.method(kind: kind, step: .requestCode)
            request.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .requestCode)
            for (hk, hv) in headers { request.setValue(hv, forHTTPHeaderField: hk) }
            _ = try? await URLSession.shared.data(for: request)
        }

        let code = try await twoFactorProvider(kind == .sms ? .smsCode : .trustedDeviceCode)
        guard TwoFactorDiagnostics.isValidCode(code) else {
            throw SayoError("Enter a 6-digit ASCII verification code.")
        }
        guard let submitURL = URL(string: GrandSlamTwoFactorProtocol.path(kind: kind, step: .submitCode)) else {
            throw SayoError("Invalid 2FA verification URL.")
        }
        var submitReq = URLRequest(url: submitURL, timeoutInterval: 15)
        submitReq.httpMethod = GrandSlamTwoFactorProtocol.method(kind: kind, step: .submitCode)
        submitReq.httpBody = try GrandSlamTwoFactorProtocol.body(kind: kind, step: .submitCode, code: code)
        for (hk, hv) in headers { submitReq.setValue(hv, forHTTPHeaderField: hk) }

        let respData: Data
        let resp: URLResponse
        do {
            (respData, resp) = try await URLSession.shared.data(for: submitReq)
        } catch {
            throw SayoError(TwoFactorDiagnostics.networkFailure(
                factor: kind,
                action: "Code verification",
                error: error
            ))
        }
        let httpCode = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(httpCode) {
            throw SayoError(TwoFactorDiagnostics.responseFailure(
                status: httpCode,
                body: respData,
                factor: kind,
                action: "Code verification"
            ))
        }
    }
}
