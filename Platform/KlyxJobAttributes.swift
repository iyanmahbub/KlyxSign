//
//  KlyxJobAttributes.swift
//  KlyxSignLiveActivity
//
//  The ActivityKit contract. Shared logic, but the file is compiled into BOTH the app
//  and the extension: ActivityKit requires the `ActivityAttributes` type to be identical
//  on both sides, and the app cannot import the extension module (a widget extension is
//  not importable from the host).
//
//  It therefore has to stay pure: Foundation + ActivityKit only, no engine type, no
//  bundle lookup, no shared state. Everything it displays arrives in `ContentState`;
//  the optional six-digit pairing code is populated only for a pairing activity.
//

import ActivityKit
import Foundation

/// What a job is, so the Lock Screen can label it without a localisation table.
enum KlyxJobKind: String, Codable, Hashable {
    case download
    case sign
    case install
    case renewal
    case pairing

    var label: String {
        switch self {
        case .download: return "Downloading"
        case .sign: return "Signing"
        case .install: return "Installing"
        case .renewal: return "Renewing certificates"
        case .pairing: return "Pairing"
        }
    }
}

@available(iOS 16.1, *)
struct KlyxJobAttributes: ActivityAttributes {

    /// Fixed for the life of the activity.
    public struct ContentState: Codable, Hashable {
        /// Human-readable subject: the app being signed, or the certificate count.
        var subject: String
        /// 0...1, or nil when the engine has not reported progress yet.
        var progress: Double?
        /// Short status line, already localised by the app.
        var status: String
        /// Six-digit RemotePairing PIN, present only while pairing is awaiting approval.
        var pairingCode: String? = nil // swiftlint:disable:this implicit_optional_initialization
    }

    /// Stable per-job identifier, e.g. the bundle id being installed.
    var jobID: String
    var kind: KlyxJobKind
}
