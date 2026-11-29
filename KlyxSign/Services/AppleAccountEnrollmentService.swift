//
//  AppleAccountEnrollmentService.swift
//  KlyxSign
//
//  Non-destructive Apple ID certificate conflict policy. Apple Developer services can
//  list certificates but cannot return the private key created by another bootstrapper;
//  this adapter therefore reuses a serial-matched local identity or asks the user before
//  any replacement path is allowed.
//

import Foundation
import KlyxShared

@MainActor
final class AppleAccountEnrollmentService: AppleAccountPort {

    var defaultConflictPolicy: CertificateConflictPolicy { .reuseExisting }

    func resolveCertificateConflict(_ context: CertificateConflictContext,
                                    policy: CertificateConflictPolicy?) throws -> CertificateConflictResolution {
        let selectedPolicy = policy ?? defaultConflictPolicy
        let now = Date()
        let active = context.activeCertificates.filter { certificate in
            guard let expiresAt = certificate.expiresAt else { return true }
            return expiresAt > now
        }

        if selectedPolicy != .revokeAndReplace,
           let matchingIdentity = context.localIdentities.first(where: { identity in
               identity.hasPrivateKey
                   && (identity.expiresAt.map { $0 > now } ?? true)
                   && active.contains(where: { Self.sameSerial($0.serialNumber, identity.serialNumber) })
           }) {
            if selectedPolicy == .reuseExisting {
                return .reuseExisting(certificateID: matchingIdentity.certificateID)
            }
            throw PortError.certificateConflict(
                CertificateConflictPrompt(activeCertificates: active,
                                          matchingIdentityID: matchingIdentity.certificateID)
            )
        }

        guard !active.isEmpty else { return .proceed }
        if selectedPolicy == .revokeAndReplace { return .allowReplacement }

        throw PortError.certificateConflict(
            CertificateConflictPrompt(activeCertificates: active, matchingIdentityID: nil)
        )
    }

    private static func sameSerial(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalizedSerial(lhs)
        let right = normalizedSerial(rhs)
        return !left.isEmpty && left == right
    }

    private static func normalizedSerial(_ serial: String) -> String {
        let digits = serial.uppercased().replacingOccurrences(of: ":", with: "")
        let withoutPadding = digits.drop(while: { $0 == "0" })
        return withoutPadding.isEmpty ? String(digits.suffix(1)) : String(withoutPadding)
    }
}
