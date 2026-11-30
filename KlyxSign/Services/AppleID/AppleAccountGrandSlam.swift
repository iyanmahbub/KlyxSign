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
        let cleaned = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        let rootString = cleaned.isEmpty ? AnisettePreset.defaultURL : cleaned
        guard let rootURL = URL(string: rootString) else {
            throw SayoError("Configured Anisette URL is invalid: \(rootString)")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        let urlSession = URLSession(configuration: config)
        defer { urlSession.finishTasksAndInvalidate() }

        let clientInfoURL = AnisetteSourceService.clientInfoEndpoint(for: rootURL)
        var aligned = (
            clientInfo: AnisetteClientInfo.defaultClientInfo,
            userAgent: AnisetteClientInfo.defaultUserAgent
        )
        if let (infoBytes, infoResp) = try? await urlSession.data(from: clientInfoURL),
           (infoResp as? HTTPURLResponse)?.statusCode == 200,
           let parsed = AnisetteSourceService.parseClientInfo(from: infoBytes) {
            aligned = AnisetteSourceService.alignedHeaders(from: parsed)
        }

        let v3URL = rootURL.path.hasSuffix("/v3") ? rootURL : rootURL.appendingPathComponent("v3")
        var v3Req = URLRequest(url: v3URL)
        v3Req.setValue(aligned.userAgent, forHTTPHeaderField: "User-Agent")
        let (v3Data, v3Resp) = try await urlSession.data(for: v3Req)
        guard let http = v3Resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: v3Data) as? [String: Any] else {
            throw SayoError("Anisette server at \(rootURL.host ?? rootString) did not return valid v3 headers.")
        }

        var headers = GrandSlamTwoFactorProtocol.alignedHeaders(
            clientInfo: aligned.clientInfo,
            userAgent: aligned.userAgent
        )
        for (key, rawVal) in json {
            if let strVal = rawVal as? String {
                headers[key] = strVal
            }
        }
        return AnisetteBundle(headers: headers, clientInfo: aligned.clientInfo, userAgent: aligned.userAgent)
    }

    private struct SRPCompleteResult {
        var sessionKey: Data
        var dsid: String
        var idmsToken: String
        var authUpdate: String
        var errorMessage: String?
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
                twoFactorProvider: twoFactorProvider
            )
        } else if srpResult.dsid.isEmpty || srpResult.idmsToken.isEmpty {
            throw SayoError(srpResult.errorMessage ?? "Apple ID authentication rejected.")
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
        guard let gsaURL = gsaEndpoint else { throw SayoError("GrandSlam endpoint URL is unavailable.") }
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
        let initReply = try await AppleDeveloperPortalClient.postPlist(
            to: gsaURL,
            body: initPayload,
            headers: anisetteHeaders
        )
        let initResponse = (initReply["Response"] as? [String: Any]) ?? [:]
        guard let salt = initResponse["s"] as? Data,
              let serverB = initResponse["B"] as? Data,
              let iterations = initResponse["i"] as? Int else {
            let msg = ((initResponse["Status"] as? [String: Any])?["em"] as? String)
                ?? "GrandSlam SRP init failed."
            throw SayoError(msg)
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
            throw SayoError("GrandSlam SRP-6a key agreement failed.")
        }

        var completeReq: [String: Any] = [
            "M1": srp.clientProofM1,
            "cpd": anisetteHeaders,
            "o": "complete",
            "u": email
        ]
        if let cookie = initResponse["c"] as? String { completeReq["c"] = cookie }
        let completeReply = try await AppleDeveloperPortalClient.postPlist(
            to: gsaURL,
            body: ["Header": ["Version": "1.0.1"], "Request": completeReq],
            headers: anisetteHeaders
        )
        let compResp = (completeReply["Response"] as? [String: Any]) ?? [:]
        let statusDict = (compResp["Status"] as? [String: Any]) ?? [:]
        let decryptedSPD = try decryptSPDIfPresent(compResp["spd"] as? Data, sessionKey: srp.sessionKeyK)
        return SRPCompleteResult(
            sessionKey: srp.sessionKeyK,
            dsid: (decryptedSPD["adsid"] as? String) ?? (compResp["adsid"] as? String) ?? "",
            idmsToken: (decryptedSPD["GsIdmsToken"] as? String) ?? "",
            authUpdate: (statusDict["au"] as? String) ?? "",
            errorMessage: statusDict["em"] as? String
        )
    }

    private static func fetchXcodeToken(
        dsid: String,
        idmsToken: String,
        sessionKey: Data,
        anisette: AnisetteBundle
    ) async throws -> String {
        guard let gsaURL = gsaEndpoint else { throw SayoError("GrandSlam URL missing.") }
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
        throw SayoError("Could not obtain Xcode Developer Services token (`com.apple.gs.xcode.auth`).")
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
