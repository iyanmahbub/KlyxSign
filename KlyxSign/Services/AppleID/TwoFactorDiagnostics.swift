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
