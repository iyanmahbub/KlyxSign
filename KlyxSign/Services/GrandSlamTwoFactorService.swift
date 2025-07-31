//
//  GrandSlamTwoFactorService.swift
//  KlyxSign/Services
//
//  Pure protocol layer for GrandSlam's JSON 2FA exchange (gsa.apple.com/auth).
//  Every Apple ID authentication request since October 2026 must carry the
//  X-Mme-Client-Info and User-Agent the anisette server reported at
//  /v3/client_info — a misaligned request is refused before the account is
//  even evaluated. This file owns the request shapes and the response
//  envelope rules so `KlyxSign/Services/AppleID/AppleAccount.swift` delegates
//  instead of hardcoding URLs and bodies, and so every rule is unit-testable without network access.
//
//  The trusted-device channel speaks the JSON protocol first
//  (/auth/verify/trusteddevice[/securitycode]) and falls back to the older
//  GET/plist challenge flow when the JSON route answers 404/405/410 or the
//  server omits the session headers required by JSON verification. SMS remains
//  on the JSON path; unrelated server errors never trigger a fallback.
//

import Foundation
import KlyxShared

/// Endpoint and payload construction for the GrandSlam JSON 2FA protocol.
enum GrandSlamTwoFactorProtocol {

    enum Step: Sendable, Equatable {
        case requestCode
        case submitCode
    }

    /// Values issued by the GrandSlam session response and required by Apple's
    /// current JSON verification routes. Header names are matched case-insensitively.
    struct SessionHeaders: Equatable, Sendable {
        var sessionID: String?
        var scnt: String?

        var isComplete: Bool {
            Self.hasValue(sessionID) && Self.hasValue(scnt)
        }

        mutating func merge(_ incoming: SessionHeaders) {
            if Self.hasValue(incoming.sessionID) { sessionID = incoming.sessionID }
            if Self.hasValue(incoming.scnt) { scnt = incoming.scnt }
        }

        private static func hasValue(_ value: String?) -> Bool {
            guard let value else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// JSON protocol endpoints. Symmetric for both second factors.
    static let sessionPath = "https://gsa.apple.com/auth"
    static let phoneRequestPath = "https://gsa.apple.com/auth/verify/phone"
    static let phoneSubmitPath = "https://gsa.apple.com/auth/verify/phone/securitycode"
    static let trustedDeviceRequestPath = "https://gsa.apple.com/auth/verify/trusteddevice"
    static let trustedDeviceSubmitPath = "https://gsa.apple.com/auth/verify/trusteddevice/securitycode"

    /// Legacy GrandSlam bag identifiers mapped to the plist-era challenge routes.
    static let legacyTrustedDeviceBagKey = "trustedDeviceSecondaryAuth"
    static let legacyValidateCodeBagKey = "validateCode"
    static let legacyTrustedDeviceRequestPath = "https://gsa.apple.com/auth/verify/trusteddevice"
    static let legacyTrustedDeviceSubmitPath = "https://gsa.apple.com/grandslam/GsService2/validate"
    static let legacySecurityCodeHeader = "security-code"
    private static let legacyEndpointBag = [
        legacyTrustedDeviceBagKey: legacyTrustedDeviceRequestPath,
        legacyValidateCodeBagKey: legacyTrustedDeviceSubmitPath
    ]

    static func path(kind: SecondFactor, step: Step) -> String {
        switch (kind, step) {
        case (.sms, .requestCode): return phoneRequestPath
        case (.sms, .submitCode): return phoneSubmitPath
        case (.trustedDevice, .requestCode): return trustedDeviceRequestPath
        case (.trustedDevice, .submitCode): return trustedDeviceSubmitPath
        }
    }

    static func method(kind: SecondFactor, step: Step) -> String {
        switch step {
        case .requestCode: return "PUT"
        case .submitCode: return "POST"
        }
    }

    /// JSON bodies, matching the protocol's `phoneNumber`/`securityCode`/`mode`
    /// envelope. `code` is required for submit steps.
    static func body(kind: SecondFactor, step: Step, code: String? = nil) throws -> Data {
        let trimmed = (code ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard step != .submitCode || !trimmed.isEmpty else {
            throw NSError(domain: "KlyxSign.GrandSlamTwoFactor", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "A security code is required for code submission."
            ])
        }
        var payload: [String: Any] = ["mode": modeValue(kind)]
        switch (kind, step) {
        case (.sms, .requestCode):
            payload["phoneNumber"] = ["id": 1]
        case (.sms, .submitCode):
            payload["phoneNumber"] = ["id": 1]
            payload["securityCode"] = ["code": trimmed]
        case (.trustedDevice, .requestCode):
            break
        case (.trustedDevice, .submitCode):
            payload["securityCode"] = ["code": trimmed]
        }
        return try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
    }

    static func modeValue(_ kind: SecondFactor) -> String {
        kind == .sms ? "sms" : "trustedDevice"
    }

    /// Statuses that mean "this account/server has no JSON route for this
    /// challenge yet" — the only condition under which the legacy compatibility
    /// route is tried. Anything else is handled as a protocol answer.
    static func isLegacyOnlyStatus(_ status: Int) -> Bool {
        status == 404 || status == 405 || status == 410
    }

    static func shouldUseLegacyTrustedDeviceFallback(
        kind: SecondFactor,
        status: Int
    ) -> Bool {
        kind == .trustedDevice && isLegacyOnlyStatus(status)
    }

    /// Builds the plist-era trusted-device requests. The legacy challenge is a
    /// bodyless GET; code verification sends the one-time code only in Apple's
    /// `security-code` header, never in a URL or a loggable request body.
    static func legacyRequest(kind: SecondFactor,
                              step: Step,
                              anisetteHeaders: [String: String],
                              identityToken: String,
                              code: String? = nil) throws -> URLRequest? {
        guard kind == .trustedDevice else { return nil }
        let bagKey = step == .requestCode ? legacyTrustedDeviceBagKey : legacyValidateCodeBagKey
        guard let endpoint = legacyEndpointBag[bagKey], let url = URL(string: endpoint) else {
            throw NSError(domain: "KlyxSign.GrandSlamTwoFactor", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "Invalid legacy trusted-device verification URL."
            ])
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        var headers = anisetteHeaders
        func setHeader(_ value: String, named name: String) {
            for existing in Array(headers.keys)
            where existing.caseInsensitiveCompare(name) == .orderedSame {
                headers.removeValue(forKey: existing)
            }
            headers[name] = value
        }
        let clientInfo = anisetteHeaders.first(where: {
            $0.key.caseInsensitiveCompare("X-Mme-Client-Info") == .orderedSame
        })?.value ?? AnisetteClientInfo.defaultClientInfo
        let userAgent = anisetteHeaders.first(where: {
            $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame
        })?.value ?? AnisetteClientInfo.defaultUserAgent
        setHeader(clientInfo, named: "X-Mme-Client-Info")
        setHeader(userAgent, named: "User-Agent")
        for name in AnisetteSourceService.requiredV3HeaderNames {
            if let value = anisetteHeaders.first(where: {
                $0.key.caseInsensitiveCompare(name) == .orderedSame
            })?.value {
                setHeader(value, named: name)
            }
        }
        setHeader(identityToken, named: "X-Apple-Identity-Token")
        setHeader("com.apple.gs.xcode.auth", named: "X-Apple-App-Info")
        setHeader("11.2 (11B41)", named: "X-Xcode-Version")
        setHeader("text/x-xml-plist", named: "Content-Type")
        setHeader("text/x-xml-plist", named: "Accept")
        setHeader("en-us", named: "Accept-Language")

        if step == .submitCode {
            guard let code, TwoFactorDiagnostics.isValidCode(code) else {
                throw NSError(domain: "KlyxSign.GrandSlamTwoFactor", code: 2, userInfo: [
                    NSLocalizedDescriptionKey: "Enter a 6-digit ASCII verification code."
                ])
            }
            setHeader(code, named: legacySecurityCodeHeader)
        }
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    /// Headers every auth request must carry, aligned to the anisette
    /// machine's reported client info. Pure so tests can assert the contract.
    static func alignedHeaders(clientInfo: String,
                               userAgent: String) -> [String: String] {
        [
            "X-Mme-Client-Info": clientInfo,
            "User-Agent": userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? AnisetteClientInfo.defaultUserAgent
                : userAgent
        ]
    }

    static func sessionHeaders(from rawHeaders: [String: String]) -> SessionHeaders {
        func value(named name: String) -> String? {
            rawHeaders.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame })?.value
        }
        return SessionHeaders(
            sessionID: value(named: "X-Apple-ID-Session-Id"),
            scnt: value(named: "scnt")
        )
    }

    static func sessionHeaders(from response: HTTPURLResponse) -> SessionHeaders {
        var headers: [String: String] = [:]
        for (rawName, rawValue) in response.allHeaderFields {
            guard let name = rawName as? String, let value = rawValue as? String else { continue }
            headers[name] = value
        }
        return sessionHeaders(from: headers)
    }

    static func twoFactorHeaders(anisetteHeaders: [String: String],
                                 identityToken: String,
                                 session: SessionHeaders) -> [String: String] {
        var headers = anisetteHeaders
        if let clientInfo = anisetteHeaders.first(where: {
            $0.key.caseInsensitiveCompare("X-Mme-Client-Info") == .orderedSame
        })?.value {
            headers["X-Mme-Client-Info"] = clientInfo
        }
        if let userAgent = anisetteHeaders.first(where: {
            $0.key.caseInsensitiveCompare("User-Agent") == .orderedSame
        })?.value {
            headers["User-Agent"] = userAgent
        }
        for name in AnisetteSourceService.requiredV3HeaderNames {
            if let value = anisetteHeaders.first(where: {
                $0.key.caseInsensitiveCompare(name) == .orderedSame
            })?.value {
                headers[name] = value
            }
        }
        headers["X-Apple-Identity-Token"] = identityToken
        headers["X-Apple-ID-Session-Id"] = session.sessionID
        headers["scnt"] = session.scnt
        headers["Content-Type"] = "application/json"
        headers["Accept"] = "application/json"
        return headers
    }
}

/// One parsed GrandSlam auth response envelope. Apple answers with JSON for
/// the /auth protocol and with plists elsewhere; both shapes are accepted.
struct GrandSlamAuthEnvelope: Equatable, Sendable {
    /// GrandSlam `ec` status code (negative for failures), when present.
    var errorCode: Int?
    /// GrandSlam `em` message, when present.
    var errorMessage: String?
    /// The `success` flag when the JSON answer carries one.
    var successFlag: Bool?
    /// The `au` auth-update hint ("trustedDeviceSecondaryAuth", "secondaryAuth", "repair").
    var authUpdate: String?

    static func parse(_ data: Data) -> GrandSlamAuthEnvelope? {
        let root = parseRootObject(data) ?? parsePlistRootObject(data)
        guard let root else { return nil }
        let response = (root["Response"] as? [String: Any]) ?? root
        let status = (response["Status"] as? [String: Any]) ?? response
        var envelope = GrandSlamAuthEnvelope()
        if let errorCode = status["ec"] as? Int {
            envelope.errorCode = errorCode
        }
        if let text = status["em"] as? String {
            envelope.errorMessage = text
        }
        if let flag = response["success"] as? Bool {
            envelope.successFlag = flag
        }
        if let au = status["au"] as? String {
            envelope.authUpdate = au
        }
        if envelope == GrandSlamAuthEnvelope() {
            return nil
        }
        return envelope
    }

    private static func parseRootObject(_ data: Data) -> [String: Any]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return nil }
        return object as? [String: Any]
    }

    private static func parsePlistRootObject(_ data: Data) -> [String: Any]? {
        guard let object = try? PropertyListSerialization.propertyList(from: data, format: nil) else {
            return nil
        }
        return object as? [String: Any]
    }
}

/// Diagnostics for the October 2026 client-info alignment rule: a rejection
/// caused by misaligned anisette metadata must say so, not read like a wrong
/// password.
enum GrandSlamAuthDiagnostics {

    static let missingClientInfoMessage = """
        Anisette machine data has not been fetched yet, so this request cannot be \
        client-info aligned. Choose a Mac-based anisette server in Settings, run \
        the anisette health check, and try again. Apple rejects misaligned \
        authentication requests since October 2026.
        """

    /// The rejection family Apple returns when X-Mme-Client-Info does not match
    /// the anisette data it was made for. A body that carries an explanatory
    /// error code decides first; only an unexplained 401/500/503 falls back to
    /// the machine-data reading (the same mapping the sign-in path uses).
    static func isClientInfoRejection(status: Int, body: Data) -> Bool {
        if let envelope = GrandSlamAuthEnvelope.parse(body), let code = envelope.errorCode {
            return misalignedCodes.contains(code)
        }
        return status == 401 || status == 500 || status == 503
    }

    static func clientInfoRejectionMessage(status: Int) -> String {
        "Apple rejected this sign-in because the client info does not match the anisette machine data (HTTP \(status)). "
            + "Reset anisette or choose a Mac-based anisette server in Settings, then try again."
    }

    static func loginFailureMessage(errorCode: Int?, errorMessage: String?) -> String {
        let lowered = (errorMessage ?? "").lowercased()
        if lockedAccountCodes.contains(errorCode ?? 0)
            || ["account is locked", "apple id is locked", "locked for security", "account disabled", "account is disabled"]
                .contains(where: lowered.contains) {
            return lockedAccountMessage
        }
        if invalidCredentialCodes.contains(errorCode ?? 0)
            || ["incorrect password", "password is incorrect", "apple id or password was entered incorrectly",
                "invalid password", "invalid credentials", "authentication failed"]
                .contains(where: lowered.contains) {
            return badPasswordMessage
        }
        if let errorMessage, !errorMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return errorMessage
        }
        if let errorCode {
            return "Apple ID authentication was rejected (GrandSlam error \(errorCode))."
        }
        return "Apple ID authentication was rejected by GrandSlam."
    }

    static func httpFailureMessage(status: Int, body: Data) -> String {
        if let envelope = GrandSlamAuthEnvelope.parse(body) {
            if let code = envelope.errorCode, misalignedCodes.contains(code) {
                return clientInfoRejectionMessage(status: status)
            }
            if envelope.errorCode != nil || envelope.errorMessage != nil {
                return loginFailureMessage(
                    errorCode: envelope.errorCode,
                    errorMessage: envelope.errorMessage
                )
            }
        }
        if isClientInfoRejection(status: status, body: body) {
            return clientInfoRejectionMessage(status: status)
        }
        return "GrandSlam authentication request failed (HTTP \(status))."
    }

    static func userFacingMessage(for error: Error) -> String {
        let message = error.localizedDescription
        let lowered = message.lowercased()
        if lockedAccountCodes.contains(where: { lowered.contains(String($0)) })
            || ["account is locked", "apple id is locked", "locked for security", "account disabled", "account is disabled"]
                .contains(where: lowered.contains) {
            return lockedAccountMessage
        }
        if invalidCredentialCodes.contains(where: { lowered.contains(String($0)) })
            || ["incorrect password", "password is incorrect", "apple id or password was entered incorrectly",
                "invalid password", "invalid credentials", "authentication failed"]
                .contains(where: lowered.contains) {
            return badPasswordMessage
        }
        if lowered.contains("anisette is unreachable") || lowered.contains("anisette servers are unreachable") {
            return message
        }
        if lowered.contains("grandSlam".lowercased()) && lowered.contains("http") {
            return message
        }
        return message
    }

    static let badPasswordMessage = "Incorrect Apple ID or password. Check your credentials and try again."
    static let lockedAccountMessage = "This Apple ID is locked for security reasons. Unlock it at iforgot.apple.com, then try again."
    static let invalidCredentialCodes: Set<Int> = [-20101]
    static let lockedAccountCodes: Set<Int> = [-20209, -20751]
    static let misalignedCodes: Set<Int> = [-80045, -80046, -45061]
}
