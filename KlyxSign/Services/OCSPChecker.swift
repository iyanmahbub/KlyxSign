//
//  OCSPChecker.swift
//  KlyxSign/Services
//
//  `CertificateTrustPort` adapter: performs live RFC 6960 OCSP revocation checks
//  against Apple / AIA responders over HTTP/HTTPS (`application/ocsp-request`),
//  caches recent verdicts briefly so the Certificates tab opens instantaneously,
//  and syncs revocation outcomes back into `AppState` without leaking private keys.
//
//  All TTL cache mutations, X.509 DER parsing, and OCSP network I/O are isolated
//  inside `actor OCSPVerificationActor` so `@MainActor` handles UI publishing only.
//

import Foundation
import KlyxShared

actor OCSPVerificationActor {
    private var cache: [String: CertificateTrustSnapshot] = [:]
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

    func cachedSnapshot(for certificateID: String,
                        expires: Date,
                        now: Date) -> CertificateTrustSnapshot? {
        guard let cached = cache[certificateID],
              let checkedAt = cached.checkedAt,
              now.timeIntervalSince(checkedAt) < cacheTTL else {
            return nil
        }
        if expires <= now, case .valid = cached.status {
            let expiredSnapshot = CertificateTrustSnapshot(
                certificateID: certificateID,
                status: .expired,
                responderURL: cached.responderURL,
                checkedAt: now
            )
            cache[certificateID] = expiredSnapshot
            return expiredSnapshot
        }
        return cached
    }

    func recordSnapshot(_ snapshot: CertificateTrustSnapshot) {
        cache[snapshot.certificateID] = snapshot
    }

    func verifyAndRecord(certificateID: String,
                         material: OCSPP12Material,
                         expiresAt: Date,
                         now: Date) async -> CertificateTrustSnapshot {
        let outcome = await verifyCertificate(
            leafDER: material.leafDER,
            candidateChain: material.chainDERs,
            expiresAtOverride: expiresAt,
            now: now
        )
        let snapshot = CertificateTrustSnapshot(
            certificateID: certificateID,
            status: outcome.status,
            responderURL: outcome.responderURL,
            checkedAt: now
        )
        cache[certificateID] = snapshot
        return snapshot
    }

    func verifyCertificate(
        leafDER: Data,
        candidateChain: [Data] = [],
        expiresAtOverride: Date? = nil,
        now currentNow: Date
    ) async -> (status: OCSPCertificateStatus, responderURL: String?) {
        let parsedLeaf: ParsedX509Certificate
        do {
            parsedLeaf = try OCSPDERCodec.parseCertificate(leafDER)
        } catch {
            return (.unknown(diagnostic: error.localizedDescription), nil)
        }

        let effectiveExpiry = [parsedLeaf.notAfter, expiresAtOverride].compactMap { $0 }.min() ?? parsedLeaf.notAfter
        if effectiveExpiry <= currentNow {
            return (.expired, parsedLeaf.ocspResponderURL?.absoluteString)
        }

        guard let resolvedIssuer = OCSPDERCodec.resolveIssuerDER(
            forLeaf: leafDER,
            parsedLeaf: parsedLeaf,
            candidateChain: candidateChain
        ) else {
            return (.unknown(diagnostic: OCSPCodecError.missingIssuerCertificate.localizedDescription), nil)
        }

        let builtRequest: BuiltOCSPRequest
        do {
            builtRequest = try OCSPDERCodec.buildRequest(
                leafDER: leafDER,
                issuerDER: resolvedIssuer.issuerDER,
                allowAppleDefaultURL: resolvedIssuer.fromAppleChain
            )
        } catch {
            return (.unknown(diagnostic: error.localizedDescription), nil)
        }

        var httpRequest = URLRequest(url: builtRequest.responderURL, timeoutInterval: timeoutInterval)
        httpRequest.httpMethod = "POST"
        httpRequest.httpBody = builtRequest.derBytes
        httpRequest.setValue("application/ocsp-request", forHTTPHeaderField: "Content-Type")
        httpRequest.setValue("application/ocsp-response", forHTTPHeaderField: "Accept")

        do {
            let (responseData, statusCode) = try await transport(httpRequest)
            guard (200..<300).contains(statusCode) else {
                return (
                    .unknown(diagnostic: "OCSP responder returned HTTP \(statusCode)."),
                    builtRequest.responderURL.absoluteString
                )
            }
            let parsedStatus = OCSPDERCodec.parseResponse(
                responseData,
                expectedCertID: builtRequest.certID
            )
            return (parsedStatus, builtRequest.responderURL.absoluteString)
        } catch {
            return (
                .unknown(diagnostic: OCSPChecker.describeTransportError(error)),
                builtRequest.responderURL.absoluteString
            )
        }
    }
}

@MainActor
final class OCSPChecker: CertificateTrustPort, ObservableObject {

    typealias OCSPTransport = @Sendable (URLRequest) async throws -> (Data, Int)

    static let defaultCacheTTL: TimeInterval = 300
    static let defaultTimeout: TimeInterval = 10

    @Published private(set) var isChecking = false
    private var uiCache: [String: CertificateTrustSnapshot] = [:]

    var onChange: (() -> Void)?

    private let stateProvider: () -> AppState
    private let materialLoader: ((StoredCertificate, AppState) throws -> OCSPP12Material)?
    private let verifier: OCSPVerificationActor
    private let cacheTTL: TimeInterval
    private let now: () -> Date

    init(stateProvider: @escaping () -> AppState = { AppState.shared },
         materialLoader: ((StoredCertificate, AppState) throws -> OCSPP12Material)? = nil,
         transport: OCSPTransport? = nil,
         cacheTTL: TimeInterval = OCSPChecker.defaultCacheTTL,
         timeoutInterval: TimeInterval = OCSPChecker.defaultTimeout,
         now: @escaping () -> Date = Date.init) {
        self.stateProvider = stateProvider
        self.materialLoader = materialLoader
        self.cacheTTL = cacheTTL
        self.now = now
        self.verifier = OCSPVerificationActor(
            transport: transport ?? Self.makeLiveTransport(timeoutInterval: timeoutInterval),
            cacheTTL: cacheTTL,
            timeoutInterval: timeoutInterval
        )
    }

    func cachedStatus(for certificateID: String) -> OCSPCertificateStatus {
        snapshot(for: certificateID).status
    }

    func snapshot(for certificateID: String) -> CertificateTrustSnapshot {
        let currentNow = now()
        let state = stateProvider()
        let stored = state.certificates.first { $0.id.uuidString == certificateID }

        if let existing = uiCache[certificateID] {
            if let stored, stored.expires <= currentNow {
                if case .revoked = existing.status {
                    return existing
                }
                return CertificateTrustSnapshot(
                    certificateID: certificateID,
                    status: .expired,
                    responderURL: existing.responderURL,
                    checkedAt: existing.checkedAt
                )
            }
            return existing
        }

        guard let stored else {
            return CertificateTrustSnapshot(
                certificateID: certificateID,
                status: .unknown(diagnostic: "Certificate record not found."),
                responderURL: nil,
                checkedAt: nil
            )
        }
        return seededSnapshot(from: stored, now: currentNow)
    }

    func checkCertificate(_ certificateID: String, forceRefresh: Bool = false) async -> OCSPCertificateStatus {
        let currentNow = now()
        let state = stateProvider()
        guard let stored = state.certificates.first(where: { $0.id.uuidString == certificateID }) else {
            return .unknown(diagnostic: "Certificate record not found.")
        }

        if !forceRefresh,
           let cached = await verifier.cachedSnapshot(for: certificateID, expires: stored.expires, now: currentNow) {
            uiCache[certificateID] = cached
            return cached.status
        }

        isChecking = true
        defer {
            isChecking = false
            notifyChange()
        }

        let snapshot = await evaluateAndCache(stored, state: state, currentNow: currentNow)
        uiCache[certificateID] = snapshot
        mirrorToStoredCertificate(id: stored.id, status: snapshot.status, checkedAt: currentNow)
        return snapshot.status
    }

    func checkAllCertificates(forceRefresh: Bool = false) async -> [String: OCSPCertificateStatus] {
        let certs = stateProvider().certificates
        guard !certs.isEmpty else { return [:] }
        isChecking = true
        notifyChange()
        defer {
            isChecking = false
            notifyChange()
        }

        var results: [String: OCSPCertificateStatus] = [:]
        for cert in certs {
            let idString = cert.id.uuidString
            let currentNow = now()
            if !forceRefresh,
               let cached = await verifier.cachedSnapshot(for: idString, expires: cert.expires, now: currentNow) {
                uiCache[idString] = cached
                results[idString] = cached.status
                continue
            }
            let snapshot = await evaluateAndCache(cert, state: stateProvider(), currentNow: currentNow)
            uiCache[idString] = snapshot
            mirrorToStoredCertificate(id: cert.id, status: snapshot.status, checkedAt: currentNow)
            results[idString] = snapshot.status
        }
        return results
    }

    func refreshIfNeeded() async {
        _ = await checkAllCertificates(forceRefresh: false)
    }

    // MARK: - Direct Verification Seam (Injectable for Unit Tests)

    func verifyCertificate(leafDER: Data,
                           candidateChain: [Data] = [],
                           expiresAtOverride: Date? = nil) async -> (status: OCSPCertificateStatus, responderURL: String?) {
        await verifier.verifyCertificate(
            leafDER: leafDER,
            candidateChain: candidateChain,
            expiresAtOverride: expiresAtOverride,
            now: now()
        )
    }

    // MARK: - Private Helpers

    private func evaluateAndCache(_ cert: StoredCertificate,
                                  state: AppState,
                                  currentNow: Date) async -> CertificateTrustSnapshot {
        let certID = cert.id.uuidString
        if cert.expires <= currentNow {
            let status: OCSPCertificateStatus = cert.ocsp == .revoked
                ? .revoked(reason: cert.revokedAt)
                : .expired
            let snapshot = CertificateTrustSnapshot(
                certificateID: certID,
                status: status,
                responderURL: nil,
                checkedAt: currentNow
            )
            await verifier.recordSnapshot(snapshot)
            return snapshot
        }

        let material: OCSPP12Material
        do {
            if let materialLoader {
                material = try materialLoader(cert, state)
            } else {
                material = try Self.loadPublicMaterial(for: cert, state: state)
            }
        } catch {
            let snapshot = CertificateTrustSnapshot(
                certificateID: certID,
                status: .unknown(diagnostic: error.localizedDescription),
                responderURL: nil,
                checkedAt: currentNow
            )
            await verifier.recordSnapshot(snapshot)
            return snapshot
        }

        return await verifier.verifyAndRecord(
            certificateID: certID,
            material: material,
            expiresAt: cert.expires,
            now: currentNow
        )
    }

    private func seededSnapshot(from stored: StoredCertificate, now currentNow: Date) -> CertificateTrustSnapshot {
        let status: OCSPCertificateStatus
        if stored.ocsp == .revoked {
            status = .revoked(reason: stored.revokedAt)
        } else if stored.expires <= currentNow {
            status = .expired
        } else if stored.ocsp == .good,
                  let checked = stored.ocspChecked,
                  currentNow.timeIntervalSince(checked) < cacheTTL {
            status = .valid
        } else {
            status = .unknown(diagnostic: "Not verified recently. Tap Check Revocation Now.")
        }
        return CertificateTrustSnapshot(
            certificateID: stored.id.uuidString,
            status: status,
            responderURL: nil,
            checkedAt: stored.ocspChecked
        )
    }

    private func mirrorToStoredCertificate(id: UUID, status: OCSPCertificateStatus, checkedAt: Date) {
        let state = stateProvider()
        guard let idx = state.certificates.firstIndex(where: { $0.id == id }) else { return }
        switch status {
        case .valid:
            state.certificates[idx].ocsp = .good
            state.certificates[idx].revokedAt = nil
        case .revoked(let revokedDate):
            state.certificates[idx].ocsp = .revoked
            state.certificates[idx].revokedAt = revokedDate
        case .expired, .unknown:
            state.certificates[idx].ocsp = .unknown
        }
        state.certificates[idx].ocspChecked = checkedAt
        state.save()
    }

    private func notifyChange() {
        objectWillChange.send()
        onChange?()
    }

    private static func loadPublicMaterial(for cert: StoredCertificate, state: AppState) throws -> OCSPP12Material {
        if cert.fromAppleID {
            let dir = Paths.certificates.appendingPathComponent(cert.id.uuidString)
            guard let leafDER = try? Data(contentsOf: dir.appendingPathComponent("cert.der")),
                  !leafDER.isEmpty else {
                throw OCSPCodecError.unreadableP12
            }
            return OCSPP12Material(leafDER: leafDER, chainDERs: [])
        }
        guard let files = state.certificateFiles(cert) else {
            throw OCSPCodecError.unreadableP12
        }
        let extracted = try OCSPDERCodec.extractCertificatesFromP12(data: files.p12, password: files.password)
        var extraChain = extracted.chainDERs
        for profileCert in SayoCore.profileCertificates(files.profile)
        where profileCert != extracted.leafDER && !extraChain.contains(profileCert) {
            extraChain.append(profileCert)
        }
        return OCSPP12Material(leafDER: extracted.leafDER, chainDERs: extraChain)
    }

    nonisolated private static func makeLiveTransport(timeoutInterval: TimeInterval) -> OCSPTransport {
        return { request in
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = timeoutInterval
            config.timeoutIntervalForResource = timeoutInterval
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            return (data, code)
        }
    }

    nonisolated static func describeTransportError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut:
                return "OCSP request timed out."
            case .notConnectedToInternet:
                return "Device is offline; could not reach OCSP responder."
            case .cannotFindHost, .dnsLookupFailed:
                return "OCSP responder host could not be resolved."
            case .cannotConnectToHost:
                return "Connection refused by OCSP responder."
            default:
                return "OCSP network error (\(urlError.code.rawValue))."
            }
        }
        return "Could not reach OCSP responder."
    }
}
