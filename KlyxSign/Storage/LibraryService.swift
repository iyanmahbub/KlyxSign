//
//  LibraryService.swift
//  KlyxSign/Storage
//
//  `LibraryPort` over the signer's signed-app list, enriched with certificate OCSP
//  trust status, expiry metadata, and kept-original availability.
//

import Foundation
import KlyxShared

@MainActor
final class LibraryService: LibraryPort {

    private let stateProvider: () -> AppState
    private weak var keptOriginals: KeptOriginalsStore?
    private weak var trustPort: CertificateTrustPort?
    private weak var crashGuard: TweakCrashGuardPort?

    init(stateProvider: @escaping () -> AppState = { AppState.shared },
         keptOriginals: KeptOriginalsStore? = nil,
         trustPort: CertificateTrustPort? = nil,
         crashGuard: TweakCrashGuardPort? = nil) {
        self.stateProvider = stateProvider
        self.keptOriginals = keptOriginals
        self.trustPort = trustPort
        self.crashGuard = crashGuard
    }

    func apps() -> [SignedAppSummary] {
        let state = stateProvider()
        return state.signed.map { app in
            buildSummary(for: app, state: state)
        }
    }

    func remove(_ id: String) throws {
        let state = stateProvider()
        guard let uuid = UUID(uuidString: id),
              let index = state.signed.firstIndex(where: { $0.id == uuid }) else {
            throw LibraryError.notFound(id)
        }
        state.deleteSigned(state.signed[index])
        keptOriginals?.removeRecipe(appID: id)
    }

    private func buildSummary(for app: SignedApp, state: AppState) -> SignedAppSummary {
        let appID = app.id.uuidString
        let recipe = keptOriginals?.recipe(forAppID: appID, fallbackBundleID: app.bundleID)
        let matchingCert = app.certificateID.flatMap { id in
            state.certificates.first { $0.id == id }
        } ?? state.certificates.first { $0.nickname == app.certificateName }

        let resolvedExpiresAt = app.validUntil ?? matchingCert?.expires
        let resolvedTrust = resolveTrustStatus(
            for: app,
            certificate: matchingCert,
            expiresAt: resolvedExpiresAt
        )
        let hasOriginal = checkOriginalAvailable(for: app, recipe: recipe, state: state)
        let tweaks = app.tweaks.isEmpty ? (recipe?.injectedTweaks ?? []) : app.tweaks
        let crashRecord = crashGuard?.record(for: appID) ?? crashGuard?.record(for: app.bundleID)

        return SignedAppSummary(
            id: appID,
            name: app.name,
            bundleID: app.bundleID,
            version: app.version,
            signedAt: app.signedAt,
            expiresAt: resolvedExpiresAt,
            certificateID: (app.certificateID ?? matchingCert?.id)?.uuidString,
            certificateName: app.certificateName,
            trustStatus: resolvedTrust,
            isContainerApp: app.container == true || recipe?.targetMode == .guestContainer,
            hasKeptOriginal: hasOriginal,
            overrides: recipe?.overrides ?? .none,
            tweaks: tweaks,
            tweakSafeModeEnabled: crashRecord?.tweakSafeModeEnabled ?? false,
            consecutiveRapidCrashCount: crashRecord?.consecutiveRapidCrashCount ?? 0
        )
    }

    private func resolveTrustStatus(for app: SignedApp,
                                    certificate: StoredCertificate?,
                                    expiresAt: Date?) -> OCSPCertificateStatus {
        if let certID = (app.certificateID ?? certificate?.id)?.uuidString,
           let cached = trustPort?.cachedStatus(for: certID) {
            if case .revoked = cached { return cached }
            if let expiresAt, expiresAt <= Date() { return .expired }
            return cached
        }
        if let expiresAt, expiresAt <= Date() {
            return .expired
        }
        if let certificate {
            if certificate.ocsp == .revoked { return .revoked(reason: certificate.revokedAt, crlReason: nil) }
            if certificate.isExpired { return .expired }
            if certificate.ocsp == .good { return .valid }
        }
        return .unknown(diagnostic: "Not checked yet")
    }

    private func checkOriginalAvailable(for app: SignedApp,
                                        recipe: SavedAppSigningRecipe?,
                                        state: AppState) -> Bool {
        let candidateBundleID = recipe?.originalBundleID ?? app.bundleID
        if keptOriginals?.hasOriginal(
            sha256Hex: recipe?.originalSHA256Hex,
            bundleID: candidateBundleID
        ) == true {
            return true
        }
        if let libraryID = app.libraryID,
           let imported = state.library.first(where: { $0.id == libraryID }) {
            return FileManager.default.fileExists(atPath: state.appURL(imported).path)
        }
        return false
    }
}

enum LibraryError: LocalizedError {
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "No signed app with id \(id). It may have been removed already."
        }
    }
}
