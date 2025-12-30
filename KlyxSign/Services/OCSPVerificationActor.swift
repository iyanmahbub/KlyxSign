//
//  OCSPVerificationActor.swift
//  KlyxSign/Services
//
//  The network-touching core of OCSP verification: nonce-bearing RFC 6960
//  requests, responder try-next failover, and the hardened verdict cache.
//  Isolated in an actor so `OCSPChecker` (@MainActor) handles UI publishing
//  only. Split from `OCSPChecker.swift` to keep each file within the lint
//  budget; the seam between them is `OCSPVerificationOutcome`.
//

import Foundation
import KlyxShared
import Security

/// Result of one verification round, beyond the bare status.
struct OCSPVerificationOutcome: Sendable {
    var status: OCSPCertificateStatus
    var responderURL: String?
    var nextUpdate: Date?
}

actor OCSPVerificationActor {
    private struct CacheEntry {
        var snapshot: CertificateTrustSnapshot
        var nextUpdate: Date?
        var materialFingerprint: String?
    }

    private var cache: [String: CacheEntry] = [:]
    private let transport: OCSPChecker.OCSPTransport
    private let cacheTTL: TimeInterval
    private let timeoutInterval: TimeInterval

    init(transport: @escaping OCSPChecker.OCSPTransport,
         cacheTTL: TimeInterval,
         timeoutInterval: TimeInterval) {
        self.transport = transport
        self.cacheTTL = cacheTTL
        self.timeoutInterval = timeoutInterval
    }

    /// Returns a cached verdict only when it is safe to reuse: the recorded
    /// material fingerprint matches (a re-imported or renewed certificate can
    /// never inherit a stale verdict), and — for `.valid` — the entry is inside
    /// both the TTL and the responder's own nextUpdate. `.revoked` outlives the
    /// TTL: revocation is monotonic.
    func cachedSnapshot(for certificateID: String,
                        expires: Date,
                        now: Date,
                        materialFingerprint: String? = nil) -> CertificateTrustSnapshot? {
        guard let entry = cache[certificateID] else { return nil }
        if let recorded = entry.materialFingerprint,
           let provided = materialFingerprint,
           recorded != provided {
            cache.removeValue(forKey: certificateID)
            return nil
        }
        let cached = entry.snapshot
        guard let checkedAt = cached.checkedAt,
              now.timeIntervalSince(checkedAt) < cacheTTL else {
            if case .revoked = cached.status {
                return cached
            }
            return nil
        }
        if expires <= now, case .valid = cached.status {
            let expiredSnapshot = CertificateTrustSnapshot(
                certificateID: certificateID,
                status: .expired,
                responderURL: cached.responderURL,
                checkedAt: now
            )
            cache[certificateID] = CacheEntry(
                snapshot: expiredSnapshot,
                nextUpdate: entry.nextUpdate,
                materialFingerprint: entry.materialFingerprint
            )
            return expiredSnapshot
        }
        if case .valid = cached.status, let nextUpdate = entry.nextUpdate, now >= nextUpdate {
            return nil
        }
        return cached
    }

    func recordSnapshot(_ snapshot: CertificateTrustSnapshot,
                        materialFingerprint: String? = nil,
                        nextUpdate: Date? = nil) {
        cache[snapshot.certificateID] = CacheEntry(
            snapshot: snapshot,
            nextUpdate: nextUpdate,
            materialFingerprint: materialFingerprint
        )
    }

    func verifyAndRecord(certificateID: String,
                         material: OCSPP12Material,
                         expiresAt: Date,
                         now: Date,
                         materialFingerprint: String? = nil,
                         nonce: Data? = nil) async -> CertificateTrustSnapshot {
        let outcome = await verifyCertificate(
            leafDER: material.leafDER,
            candidateChain: material.chainDERs,
            expiresAtOverride: expiresAt,
            now: now,
            nonce: nonce
        )
        let snapshot = CertificateTrustSnapshot(
            certificateID: certificateID,
            status: outcome.status,
            responderURL: outcome.responderURL,
            checkedAt: now
        )
        cache[certificateID] = CacheEntry(
            snapshot: snapshot,
            nextUpdate: outcome.nextUpdate,
            materialFingerprint: materialFingerprint
        )
        return snapshot
    }

    func verifyCertificate(
        leafDER: Data,
        candidateChain: [Data] = [],
        expiresAtOverride: Date? = nil,
        now currentNow: Date,
        nonce: Data? = nil
    ) async -> OCSPVerificationOutcome {
        let parsedLeaf: ParsedX509Certificate
        do {
            parsedLeaf = try OCSPDERCodec.parseCertificate(leafDER)
        } catch {
            return OCSPVerificationOutcome(status: .unknown(diagnostic: error.localizedDescription),
                                           responderURL: nil, nextUpdate: nil)
        }

        let effectiveExpiry = [parsedLeaf.notAfter, expiresAtOverride].compactMap { $0 }.min() ?? parsedLeaf.notAfter
        if effectiveExpiry <= currentNow {
            return OCSPVerificationOutcome(status: .expired,
                                           responderURL: parsedLeaf.ocspResponderURL?.absoluteString,
                                           nextUpdate: nil)
        }

        guard let resolvedIssuer = OCSPDERCodec.resolveIssuerDER(
            forLeaf: leafDER,
            parsedLeaf: parsedLeaf,
            candidateChain: candidateChain
        ) else {
            return OCSPVerificationOutcome(
                status: .unknown(diagnostic: OCSPCodecError.missingIssuerCertificate.localizedDescription),
                responderURL: nil, nextUpdate: nil
            )
        }

        let requestNonce = nonce ?? Self.makeNonce()
        let builtRequest: BuiltOCSPRequest
        do {
            builtRequest = try OCSPDERCodec.buildRequest(
                leafDER: leafDER,
                issuerDER: resolvedIssuer.issuerDER,
                allowAppleDefaultURL: resolvedIssuer.fromAppleChain,
                nonce: requestNonce
            )
        } catch {
            return OCSPVerificationOutcome(status: .unknown(diagnostic: error.localizedDescription),
                                           responderURL: nil, nextUpdate: nil)
        }

        // Try each responder in turn; the first definitive verdict wins and a
        // non-definitive answer (network error, HTTP error, malformed or
        // replay-suspect response) falls through to the next candidate.
        var attempts: [String] = []
        for responderURL in builtRequest.responderURLs {
            var httpRequest = URLRequest(url: responderURL, timeoutInterval: timeoutInterval)
            httpRequest.httpMethod = "POST"
            httpRequest.httpBody = builtRequest.derBytes
            httpRequest.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
            httpRequest.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")
            do {
                let (responseData, statusCode) = try await transport(httpRequest)
                guard (200..<300).contains(statusCode) else {
                    attempts.append("\(responderURL.absoluteString): HTTP \(statusCode)")
                    continue
                }
                let outcome = OCSPDERCodec.parseResponseOutcome(
                    responseData,
                    expectedCertID: builtRequest.certID,
                    expectedNonce: requestNonce
                )
                switch outcome.status {
                case .valid, .revoked:
                    return OCSPVerificationOutcome(
                        status: outcome.status,
                        responderURL: responderURL.absoluteString,
                        nextUpdate: outcome.nextUpdate
                    )
                case .expired, .unknown:
                    attempts.append("\(responderURL.absoluteString): \(outcome.status.detailText)")
                }
            } catch {
                attempts.append("\(responderURL.absoluteString): \(OCSPChecker.describeTransportError(error))")
            }
        }
        let summary = attempts.isEmpty
            ? "No OCSP responder was reachable."
            : attempts.joined(separator: " ")
        return OCSPVerificationOutcome(
            status: .unknown(diagnostic: summary),
            responderURL: builtRequest.responderURL.absoluteString,
            nextUpdate: nil
        )
    }

    /// 16 cryptographically random nonce bytes (RFC 6960 leaves the size open).
    nonisolated static func makeNonce() -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }
}
