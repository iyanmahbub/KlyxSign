//
//  CertificateService.swift
//  KlyxSign
//
//  `CertificatePort` over the signer's certificate list plus `CertificateSyncService`
//  and `BackgroundRenewalService`.
//
//  Note on names: the port returns `CertificateSummary`, not the vendored
//  `StoredCertificate`, so the Certificates screen's status row and the Siri intent can
//  be written without importing the signer.
//

import Foundation

@MainActor
final class CertificateService: CertificatePort {

    private var state: AppState { AppState.shared }

    func certificates() -> [CertificateSummary] {
        let mirrored = CertificateSyncService.shared.enginesHaveCertificate
        return state.certificates.map {
            CertificateSummary(id: $0.id.uuidString,
                               nickname: $0.nickname,
                               expiresAt: $0.expires,
                               daysLeft: $0.daysLeft,
                               isMirroredToEngines: mirrored)
        }
    }

    func refresh() async -> RenewalReport {
        let all = state.certificates
        let due = all.filter { $0.daysLeft <= BackgroundRenewalService.renewalThresholdDays }
        let needsUser = due.filter { $0.fromAppleID }.count

        let completed = await BackgroundRenewalService.shared.renewIfNeeded()

        // Re-read after the sweep: renewal can revoke and replace entries. `renewed`
        // counts certificates that actually left the due set — the sweep flags the
        // rest instead of pretending to have replaced them.
        let stillDue = state.certificates.filter {
            $0.daysLeft <= BackgroundRenewalService.renewalThresholdDays && !$0.fromAppleID
        }
        let renewed = max(0, due.count - needsUser - stillDue.count)

        return RenewalReport(checked: all.count,
                             renewed: renewed,
                             needsInteraction: needsUser,
                             expiringSoon: stillDue.count,
                             failures: completed ? [] : [BackgroundRenewalService.shared.lastResult ?? "Renewal failed."])
    }

    @discardableResult
    func syncToEngines() -> Bool {
        CertificateSyncService.shared.syncCurrentCertificate(from: state)
    }
}
