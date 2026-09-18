//
//  AppleAccountGrandSlam.swift
//  KlyxSign/Services/AppleID
//
//  Anisette v3 header alignment, GrandSlam SRP-6a (`KlyxSRP6a`) authentication,
//  two-factor verification, and Xcode Developer Services token exchange for
//  `AppleAccount`.
//

import CommonCrypto
import CryptoKit
import Foundation
import KlyxShared
import Security

extension AppleAccount {

    static func fetchAnisetteHeaders(baseURLString: String) async throws -> AnisetteBundle {
        let candidates = AnisetteSourceService.loginFallbackURLs(configuredURLString: baseURLString)
        guard !candidates.isEmpty else {
            throw KlyxSignError(AnisetteSourceService.loginUnreachableMessage(failures: [
                "The configured URL is invalid and no built-in endpoint is available."
            ]))
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 24
        let urlSession = URLSession(configuration: config)
        defer { urlSession.finishTasksAndInvalidate() }

        var failures: [String] = []
        for rootURL in candidates {
            try Task.checkCancellation()
            let host = rootURL.host ?? rootURL.absoluteString
            do {
                let clientInfoURL = AnisetteSourceService.clientInfoEndpoint(for: rootURL)
                var clientInfoRequest = URLRequest(url: clientInfoURL, timeoutInterval: 10)
                clientInfoRequest.httpMethod = "GET"
                clientInfoRequest.setValue("application/json", forHTTPHeaderField: "Accept")
                clientInfoRequest.setValue(AnisetteClientInfo.defaultUserAgent, forHTTPHeaderField: "User-Agent")
                let (infoBytes, infoResponse) = try await urlSession.data(for: clientInfoRequest)
                guard let infoHTTP = infoResponse as? HTTPURLResponse else {
                    failures.append("\(host): /v3/client_info returned a non-HTTP response.")
                    continue
                }
                guard (200..<300).contains(infoHTTP.statusCode) else {
                    failures.append("\(host): /v3/client_info returned HTTP \(infoHTTP.statusCode).")
                    continue
                }
                guard let clientInfo = AnisetteSourceService.parseClientInfo(from: infoBytes) else {
                    failures.append("\(host): /v3/client_info did not contain valid client_info metadata.")
                    continue
                }

                let aligned = AnisetteSourceService.alignedHeaders(from: clientInfo)
                let v3URL = AnisetteSourceService.v3Endpoint(for: rootURL)
                var v3Request = URLRequest(url: v3URL, timeoutInterval: 10)
                v3Request.httpMethod = "GET"
                v3Request.setValue(aligned.userAgent, forHTTPHeaderField: "User-Agent")
                v3Request.setValue(aligned.clientInfo, forHTTPHeaderField: "X-Mme-Client-Info")
                v3Request.setValue("application/json", forHTTPHeaderField: "Accept")
                let (v3Data, v3Response) = try await urlSession.data(for: v3Request)
                guard let v3HTTP = v3Response as? HTTPURLResponse else {
                    failures.append("\(host): /v3 returned a non-HTTP response.")
                    continue
                }
                guard (200..<300).contains(v3HTTP.statusCode) else {
                    failures.append("\(host): /v3 returned HTTP \(v3HTTP.statusCode).")
                    continue
                }
                guard let headers = AnisetteSourceService.parseV3Headers(from: v3Data, clientInfo: clientInfo) else {
                    failures.append("\(host): /v3 returned invalid or incomplete anisette headers.")
                    continue
                }
                return AnisetteBundle(
                    headers: headers,
                    clientInfo: aligned.clientInfo,
                    userAgent: aligned.userAgent
                )
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failures.append("\(host): \(anisetteFailureDetail(error)).")
            }
        }
        throw KlyxSignError(AnisetteSourceService.loginUnreachableMessage(failures: failures))
    }

    private static func anisetteFailureDetail(_ error: Error) -> String {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
            return "request timed out"
        }
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorNotConnectedToInternet {
            return "device is offline"
        }
        return "request failed (\(error.localizedDescription))"
    }

    private struct SRPCompleteResult {
        var sessionKey: Data
        var dsid: String
        var idmsToken: String
        var authUpdate: String
        var errorCode: Int?
        var errorMessage: String?
        var twoFactorSession: GrandSlamTwoFactorProtocol.SessionHeaders
    }

    static func authenticateGrandSlam(
        email: String,
        password: String,
        anisette: AnisetteBundle,
        twoFactorProvider: @escaping @MainActor (AppleTwoFactorChallenge) async throws -> String
    ) async throws -> SessionCredentials {
        let srpResult = try await executeSRP6aExchange(
            email: email,
            password: password,
            anisetteHeaders: anisette.headers
        )

        if srpResult.authUpdate.localizedCaseInsensitiveContains("secondaryauth") {
            let factor: SecondFactor = srpResult.authUpdate.lowercased().contains("sms") ? .sms : .trustedDevice
            try await verifyTwoFactor(
                kind: factor,
                dsid: srpResult.dsid,
                idmsToken: srpResult.idmsToken,
                anisette: anisette,
                session: srpResult.twoFactorSession,
                twoFactorProvider: twoFactorProvider
            )
        } else if srpResult.dsid.isEmpty || srpResult.idmsToken.isEmpty {
            throw KlyxSignError(GrandSlamAuthDiagnostics.loginFailureMessage(
                errorCode: srpResult.errorCode,
                errorMessage: srpResult.errorMessage
            ))
        }

        let xcodeToken = try await fetchXcodeToken(
            dsid: srpResult.dsid,
            idmsToken: srpResult.idmsToken,
            sessionKey: srpResult.sessionKey,
            anisette: anisette
        )
        let (teamID, teamName) = try await AppleDeveloperPortalClient.fetchPrimaryTeam(
            dsid: srpResult.dsid,
            xcodeToken: xcodeToken,
            anisetteHeaders: anisette.headers
        )
        return SessionCredentials(
            dsid: srpResult.dsid,
            idmsToken: srpResult.idmsToken,
            xcodeToken: xcodeToken,
            teamID: teamID,
            teamName: teamName,
            clientInfo: anisette.clientInfo,
            userAgent: anisette.userAgent
        )
    }

    private static func executeSRP6aExchange(
        email: String,
        password: String,
        anisetteHeaders: [String: String]
    ) async throws -> SRPCompleteResult {
        guard let gsaURL = gsaEndpoint else { throw KlyxSignError("GrandSlam endpoint URL is unavailable.") }
        var randomBytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        var srp = KlyxSRP6a.initializeClient(ephemeralRandom32: Data(randomBytes))

        let initPayload: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "A2k": srp.clientPublicA,
                "cpd": anisetteHeaders,
                "o": "init",
                "ps": ["s2k", "s2k_fo"],
                "u": email
            ]
        ]
        let initHTTP = try await AppleDeveloperPortalClient.postPlistWithResponse(
            to: gsaURL,
            body: initPayload,
            headers: anisetteHeaders
        )
        var twoFactorSession = GrandSlamTwoFactorProtocol.sessionHeaders(from: initHTTP.headers)
        let initResponse = (initHTTP.propertyList["Response"] as? [String: Any]) ?? [:]
        guard let salt = initResponse["s"] as? Data,
              let serverB = initResponse["B"] as? Data,
              let iterations = initResponse["i"] as? Int else {
            let status = (initResponse["Status"] as? [String: Any]) ?? [:]
            throw KlyxSignError(GrandSlamAuthDiagnostics.loginFailureMessage(
                errorCode: status["ec"] as? Int,
                errorMessage: status["em"] as? String
            ))
        }

        let protocolName = (initResponse["sp"] as? String) ?? "s2k"
        let passwordKey = deriveSRPPasswordKey(
            password: password,
            salt: salt,
            iterations: iterations,
            foMode: protocolName == "s2k_fo"
        )
        guard KlyxSRP6a.completeHandshake(
            state: &srp,
            username: email,
            passwordKey: passwordKey,
            salt: salt,
            serverPublicB: serverB
        ) else {
            throw KlyxSignError("GrandSlam SRP-6a key agreement failed.")
        }

        var completeReq: [String: Any] = [
            "M1": srp.clientProofM1,
            "cpd": anisetteHeaders,
            "o": "complete",
            "u": email
        ]
        if let cookie = initResponse["c"] as? String { completeReq["c"] = cookie }
        let completeHTTP = try await AppleDeveloperPortalClient.postPlistWithResponse(
            to: gsaURL,
            body: ["Header": ["Version": "1.0.1"], "Request": completeReq],
            headers: anisetteHeaders
        )
        twoFactorSession.merge(GrandSlamTwoFactorProtocol.sessionHeaders(from: completeHTTP.headers))
        let compResp = (completeHTTP.propertyList["Response"] as? [String: Any]) ?? [:]
        let statusDict = (compResp["Status"] as? [String: Any]) ?? [:]
        let decryptedSPD = try decryptSPDIfPresent(compResp["spd"] as? Data, sessionKey: srp.sessionKeyK)
        return SRPCompleteResult(
            sessionKey: srp.sessionKeyK,
            dsid: (decryptedSPD["adsid"] as? String) ?? (compResp["adsid"] as? String) ?? "",
            idmsToken: (decryptedSPD["GsIdmsToken"] as? String) ?? "",
            authUpdate: (statusDict["au"] as? String) ?? "",
            errorCode: statusDict["ec"] as? Int,
            errorMessage: statusDict["em"] as? String,
            twoFactorSession: twoFactorSession
        )
    }

    private static func fetchXcodeToken(
        dsid: String,
        idmsToken: String,
        sessionKey: Data,
        anisette: AnisetteBundle
    ) async throws -> String {
        guard let gsaURL = gsaEndpoint else { throw KlyxSignError("GrandSlam URL missing.") }
        let appName = "com.apple.gs.xcode.auth"
        let checksum = Data(HMAC<SHA256>.authenticationCode(
            for: Data(("apptokens" + dsid + appName).utf8),
            using: SymmetricKey(data: sessionKey)
        ))
        let payload: [String: Any] = [
            "Header": ["Version": "1.0.1"],
            "Request": [
                "app": [appName],
                "c": checksum,
                "cpd": anisette.headers,
                "o": "apptokens",
                "t": idmsToken,
                "u": dsid
            ]
        ]
        let reply = try await AppleDeveloperPortalClient.postPlist(
            to: gsaURL,
            body: payload,
            headers: anisette.headers
        )
        let resp = (reply["Response"] as? [String: Any]) ?? [:]
        if let encryptedTokens = resp["et"] as? Data {
            let tokensPlist = try decryptSPDIfPresent(encryptedTokens, sessionKey: sessionKey)
            if let tDict = (tokensPlist["t"] as? [String: Any])?[appName] as? [String: Any],
               let token = tDict["token"] as? String {
                return token
            }
        }
        throw KlyxSignError("Could not obtain Xcode Developer Services token (`com.apple.gs.xcode.auth`).")
    }

    private static func deriveSRPPasswordKey(
        password: String,
        salt: Data,
        iterations: Int,
        foMode: Bool
    ) -> Data {
        let pwHash = Data(SHA256.hash(data: Data(password.utf8)))
        let pwInput = foMode ? Data(pwHash.map { String(format: "%02x", $0) }.joined().utf8) : pwHash
        var derived = [UInt8](repeating: 0, count: 32)
        pwInput.withUnsafeBytes { pwPtr in
            salt.withUnsafeBytes { saltPtr in
                _ = CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pwPtr.bindMemory(to: Int8.self).baseAddress,
                    pwInput.count,
                    saltPtr.bindMemory(to: UInt8.self).baseAddress,
                    salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                    UInt32(max(1, iterations)),
                    &derived,
                    derived.count
                )
            }
        }
        return Data(derived)
    }

    private static func decryptSPDIfPresent(_ encrypted: Data?, sessionKey: Data) throws -> [String: Any] {
        guard let encrypted, encrypted.count > 35 else { return [:] }
        let header = encrypted.prefix(3)
        let iv = encrypted.subdata(in: 3..<19)
        let tag = encrypted.suffix(16)
        let ciphertext = encrypted.subdata(in: 19..<(encrypted.count - 16))
        let extraKey = Data(HMAC<SHA256>.authenticationCode(
            for: Data("extra data key:".utf8),
            using: SymmetricKey(data: sessionKey)
        ))
        let plaintext = try KlyxSymmetricCrypto.aesGCMDecrypt(
            key: extraKey,
            nonce: iv,
            aad: header,
            ciphertext: ciphertext,
            tag: tag
        )
        let obj = try PropertyListSerialization.propertyList(from: plaintext, options: [], format: nil)
        return (obj as? [String: Any]) ?? [:]
    }
}
