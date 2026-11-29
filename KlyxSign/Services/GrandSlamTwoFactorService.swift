//
//  GrandSlamTwoFactorService.swift
//  KlyxSign/Services
//
//  Pure protocol layer for GrandSlam's JSON 2FA exchange (gsa.apple.com/auth).
//  Every Apple ID authentication request since October 2026 must carry the
//  X-Mme-Client-Info and User-Agent the anisette server reported at
//  /v3/client_info — a misaligned request is refused before the account is
//  even evaluated. This file owns the request shapes and the response
//  envelope rules so the vendored `GSAuth` flow (patched deterministically by
//  Tools/credential_patches.py) delegates instead of hardcoding URLs and
//  bodies, and so every rule is unit-testable without network access.
//
//  The trusted-device channel speaks the JSON protocol first
//  (/auth/verify/trusteddevice[/securitycode]) and falls back to the legacy
//  bag endpoints (trustedDeviceSecondaryAuth / validateCode) only when the
//  JSON route answers 404/405/410 — servers and accounts still on the
//  plist-era challenge keep working unchanged.
//

import Foundation

/// Endpoint and payload construction for the GrandSlam JSON 2FA protocol.
enum GrandSlamTwoFactorProtocol {

    enum Step: Sendable, Equatable {
        case requestCode
        case submitCode
    }

    /// JSON protocol endpoints. Symmetric for both second factors.
    static let sessionPath = "https://gsa.apple.com/auth"
    static let phoneRequestPath = "https://gsa.apple.com/auth/verify/phone"
    static let phoneSubmitPath = "https://gsa.apple.com/auth/verify/phone/securitycode"
    static let trustedDeviceRequestPath = "https://gsa.apple.com/auth/verify/trusteddevice"
    static let trustedDeviceSubmitPath = "https://gsa.apple.com/auth/verify/trusteddevice/securitycode"

    /// Legacy bag keys for accounts still on the plist-era challenge.
    static let legacyTrustedDeviceBagKey = "trustedDeviceSecondaryAuth"
    static let legacyValidateCodeBagKey = "validateCode"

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
    /// challenge yet" — the only condition under which the legacy bag
    /// endpoints are tried. Anything else is handled as a protocol answer.
    static func isLegacyOnlyStatus(_ status: Int) -> Bool {
        status == 404 || status == 405 || status == 410
    }

    /// Headers every auth request must carry, aligned to the anisette
    /// machine's reported client info. Pure so tests can assert the contract.
    static func alignedHeaders(clientInfo: String,
                               userAgent: String) -> [String: String] {
        [
            "X-Mme-Client-Info": clientInfo,
            "User-Agent": userAgent.isEmpty ? AnisetteClientInfo.defaultUserAgent : userAgent
        ]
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
        if let number = status["ec"] as? NSNumber, number == NSNumber(value: number.intValue) {
            envelope.errorCode = number.intValue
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

    static let misalignedCodes: Set<Int> = [-80045, -80046, -45061]
}
