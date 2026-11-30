//
//  TwoFactorDiagnostics.swift
//  KlyxSign/Services/AppleID
//
//  Strict validation and privacy-safe diagnostic formatting for Apple ID
//  trusted-device and SMS two-factor verification challenges.
//

import Foundation

enum TwoFactorDiagnostics {

    /// Requires exactly 6 ASCII decimal digits (`0x30...0x39`), rejecting fullwidth
    /// Unicode digits, whitespace, letters, and short/long strings.
    static func isValidCode(_ raw: String) -> Bool {
        let bytes = Array(raw.utf8)
        guard bytes.count == 6 else { return false }
        return bytes.allSatisfy { $0 >= 0x30 && $0 <= 0x39 }
    }

    static func responseFailure(
        status: Int,
        body: Data,
        factor: SecondFactor,
        action: String
    ) -> String {
        let channelLabel = factor == .sms ? "SMS" : "Trusted-device"
        let recovery: String
        if status == 429 {
            recovery = "Apple is rate-limiting \(channelLabel) verification attempts. Wait several minutes before requesting another code."
        } else if factor == .trustedDevice {
            recovery = "Confirm your trusted Apple devices are online, or try SMS fallback if the prompt does not appear."
        } else {
            recovery = "Confirm your trusted phone number can receive carrier messages and wait before resending."
        }

        var parts = ["\(action) failed (HTTP \(status))."]
        if let code = extractSafeDiagnosticCode(from: body) {
            parts.append("Code: \(code).")
        }
        parts.append(recovery)
        return parts.joined(separator: " ")
    }

    static func responseEnvelopeFailure(
        body: Data,
        factor: SecondFactor,
        action: String
    ) -> String? {
        guard let envelope = GrandSlamAuthEnvelope.parse(body) else { return nil }
        return envelopeFailure(envelope, factor: factor, action: action)
    }

    static func legacyValidationFailure(body: Data) -> String? {
        if let envelope = GrandSlamAuthEnvelope.parse(body) {
            return envelopeFailure(envelope, factor: .trustedDevice, action: "Code verification")
        }
        guard let propertyList = try? PropertyListSerialization.propertyList(from: body, options: [], format: nil),
              let root = propertyList as? [String: Any] else {
            return "Apple returned an unreadable response while verifying the legacy trusted-device code."
        }

        let response = (root["Response"] as? [String: Any]) ?? root
        let status = (response["Status"] as? [String: Any]) ?? response
        if let rawErrorCode = status["ec"] {
            guard let errorCode = integerValue(rawErrorCode) else {
                return "Apple returned an unrecognized error code while verifying the legacy trusted-device code."
            }
            let envelope = GrandSlamAuthEnvelope(
                errorCode: errorCode,
                errorMessage: nil,
                successFlag: nil,
                authUpdate: nil
            )
            return envelopeFailure(envelope, factor: .trustedDevice, action: "Code verification")
        }
        if let successFlag = response["success"] as? Bool {
            guard !successFlag else { return nil }
            let envelope = GrandSlamAuthEnvelope(
                errorCode: nil,
                errorMessage: nil,
                successFlag: false,
                authUpdate: nil
            )
            return envelopeFailure(envelope, factor: .trustedDevice, action: "Code verification")
        }
        return "Apple returned an unrecognized response while verifying the legacy trusted-device code."
    }

    private static func integerValue(_ value: Any) -> Int? {
        if let number = value as? NSNumber {
            return number.intValue
        }
        if let string = value as? String {
            return Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func envelopeFailure(
        _ envelope: GrandSlamAuthEnvelope,
        factor: SecondFactor,
        action: String
    ) -> String? {
        let channel = factor == .sms ? "SMS" : "trusted-device"
        if envelope.errorCode == -21669 {
            return "The \(channel) verification code was not accepted. Enter the newest six-digit code and try again."
        }
        if let errorCode = envelope.errorCode, errorCode != 0 {
            return "\(action) failed for \(channel) verification (GrandSlam error \(errorCode)). Check the newest code and try again."
        }
        if envelope.successFlag == false {
            return "Apple did not accept the \(channel) \(action.lowercased()). Check the latest code and try again."
        }
        return nil
    }

    static func networkFailure(
        factor: SecondFactor,
        action: String,
        error: Error
    ) -> String {
        let channelLabel = factor == .sms ? "SMS" : "Trusted-device"
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
            return "\(channelLabel) \(action.lowercased()) timed out. Check your network connection before requesting another code."
        }
        return "\(channelLabel) \(action.lowercased()) encountered a network error (\(error.localizedDescription)). Check your connection before requesting another code."
    }

    private static func extractSafeDiagnosticCode(from body: Data) -> String? {
        guard !body.isEmpty,
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            return nil
        }
        let rawCode: String?
        if let errDict = json["error"] as? [String: Any], let nested = errDict["code"] as? String {
            rawCode = nested
        } else if let top = json["code"] as? String {
            rawCode = top
        } else {
            rawCode = nil
        }
        guard let candidate = rawCode,
              !candidate.isEmpty,
              candidate.count <= 32 else {
            return nil
        }
        // Never echo strings containing spaces or 6-digit OTP-shaped substrings.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_.-")
        guard candidate.unicodeScalars.allSatisfy({ allowed.contains($0) }) else {
            return nil
        }
        if candidate.range(of: #"\d{6}"#, options: .regularExpression) != nil {
            return nil
        }
        return candidate
    }
}
