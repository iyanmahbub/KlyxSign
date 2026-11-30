//
//  SigningFailureDetails.swift
//  KlyxSign/Services/Signing
//
//  Adds the exact source path and bundle identifier to signing failures before
//  they reach the OneView transcript. Recovery errors remain unwrapped so the
//  review sheet can still offer their explicit strip/retry action.
//

import Foundation
import KlyxShared

struct SigningFailureDetails: LocalizedError, Equatable, Sendable {
    let path: String
    let bundleID: String
    let detail: String

    var errorDescription: String? {
        "\(detail) Path: \(path); bundle ID: \(bundleID)."
    }

    static func wrapping(_ error: Error, path: String, bundleID: String) -> Error {
        if error is SigningRecoveryError || error is CancellationError {
            return error
        }
        if error is SigningFailureDetails {
            return error
        }
        return SigningFailureDetails(path: path, bundleID: bundleID, detail: error.localizedDescription)
    }
}
