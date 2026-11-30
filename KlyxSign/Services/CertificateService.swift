//
//  CertificateService.swift
//  KlyxSign
//
//  `CertificatePort` over the signer's certificate list, `CertificateTrustPort`,
//  `CertificateSyncService`, and `BackgroundRenewalService`.
//

import Foundation
import KlyxShared

@MainActor
final class CertificateService: CertificatePort {

    private let stateProvider: () -> AppState
    private weak var trustPort: CertificateTrustPort?
    var onChange: (() -> Void)?

    init(stateProvider: @escaping () -> AppState = { AppState.shared },
         trustPort: CertificateTrustPort? = nil) {
        self.stateProvider = stateProvider
        self.trustPort = trustPort
    }

    func bindTrustPort(_ trustPort: CertificateTrustPort) {
        self.trustPort = trustPort
    }

    var targetUDID: String {
        get { stateProvider().settings.udid }
        set {
            stateProvider().settings.udid = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            onChange?()
        }
    }

    var compressionLevel: Int {
        get { stateProvider().settings.compressionLevel }
        set {
            stateProvider().settings.compressionLevel = max(0, min(9, newValue))
            onChange?()
        }
    }

    var appearanceMode: Int {
        get { stateProvider().settings.appearance }
        set {
            stateProvider().settings.appearance = newValue
            onChange?()
        }
    }

    var tunnelAddress: String {
        get { stateProvider().settings.tunnelAddress }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            stateProvider().settings.tunnelAddress = trimmed.isEmpty ? Klyx.pairingTunnelAddress : trimmed
            onChange?()
        }
    }

    func deleteCertificate(_ id: String) {
        guard let uuid = UUID(uuidString: id) else { return }
        let state = stateProvider()
        guard let cert = state.certificates.first(where: { $0.id == uuid }) else { return }
        state.deleteCertificate(cert)
        _ = syncToEngines()
        onChange?()
    }

    func certificates() -> [CertificateSummary] {
        let state = stateProvider()
        let selectedID = state.settings.selectedCertificate ?? state.certificates.first?.id
        return state.certificates.map { cert in
            let idString = cert.id.uuidString
            let trustSnapshot = trustPort?.snapshot(for: idString)
            let fallbackTrust: OCSPCertificateStatus = {
                if cert.ocsp == .revoked { return .revoked(reason: cert.revokedAt, crlReason: nil) }
                if cert.isExpired { return .expired }
                if cert.ocsp == .good { return .valid }
                return .unknown(diagnostic: "Not checked yet")
            }()
            let teamLabel = cert.profile.teamName.isEmpty ? cert.details.organization : cert.profile.teamName
            return CertificateSummary(
                id: idString,
                nickname: cert.nickname,
                teamName: teamLabel,
                serialNumber: cert.details.serial,
                expiresAt: cert.expires,
                daysLeft: cert.daysLeft,
                isMirroredToEngines: CertificateSyncService.shared.isSynced(cert),
                isSelected: selectedID == cert.id,
                trustStatus: trustSnapshot?.status ?? fallbackTrust,
                lastCheckedAt: trustSnapshot?.checkedAt ?? cert.ocspChecked
            )
        }
    }

    func selectCertificate(_ id: String) {
        guard let uuid = UUID(uuidString: id) else { return }
        let state = stateProvider()
        guard state.certificates.contains(where: { $0.id == uuid }) else { return }
        state.settings.selectedCertificate = uuid
        _ = syncToEngines()
        onChange?()
    }

    func refresh() async -> RenewalReport {
        let state = stateProvider()
        let all = state.certificates
        let due = all.filter { $0.daysLeft <= BackgroundRenewalService.renewalThresholdDays }
        let needsUser = due.filter { $0.fromAppleID }.count

        let completed = await BackgroundRenewalService.shared.renewIfNeeded()
        _ = await trustPort?.checkAllCertificates(forceRefresh: true)

        let refreshedState = stateProvider()
        let stillDue = refreshedState.certificates.filter {
            $0.daysLeft <= BackgroundRenewalService.renewalThresholdDays && !$0.fromAppleID
        }
        let renewed = max(0, due.count - needsUser - stillDue.count)
        onChange?()

        return RenewalReport(
            checked: all.count,
            renewed: renewed,
            needsInteraction: needsUser,
            expiringSoon: stillDue.count,
            failures: completed ? [] : [BackgroundRenewalService.shared.lastResult ?? "Renewal failed."]
        )
    }

    @discardableResult
    func syncToEngines() -> Bool {
        CertificateSyncService.shared.syncCurrentCertificate(from: stateProvider())
    }
}
