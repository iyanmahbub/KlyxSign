//
//  AppDeliveryCoordinator.swift
//  KlyxSign/Services
//
//  Smart dual-path delivery: the pairing tunnel first, loopback OTA
//  as the automatic fallback.
//
//  In `automatic` mode the coordinator checks the pairing record and the
//  LocalDevVPN tunnel (both exposed by `DeviceInstallPort`). When they are
//  ready it installs directly over the Rust pairing tunnel. When the tunnel is
//  unavailable or fails its pre-flight handshake, it falls back to the
//  loopback OTA server, which serves a generated manifest.plist and the signed
//  .ipa with RFC 7233 Range support, and opens the itms-services:// install
//  URL so iOS installd performs the install.
//
//  Fallback is deliberately narrow: a tunnel failure *after* dispatch
//  (`outcomeUnknown`) is ambiguous — the device may already have the package —
//  so it is rethrown and never retried over OTA. A busy tunnel is likewise
//  left alone. Only pre-flight failures (unavailable, not paired, handshake
//  failure) fall back, because nothing was sent yet.
//
//  Every attempt is journaled through `DeliveryAttemptJournal` with the channel
//  that actually carried the package, so delivery recovery sees the same
//  record the legacy SpringBoard path writes.

import Foundation
import KlyxShared
import UIKit

@MainActor
final class AppDeliveryCoordinator: AppDeliveryPort {
    private let device: DeviceInstallPort?
    private let ota: OTAInstaller
    private let journal: DeliveryAttemptJournal
    private let opener: (URL) async -> Bool
    private let defaults: UserDefaults

    private static let modeKey = "com.klyxsign.transportMode"

    var transportMode: InstallTransportMode {
        get {
            guard let raw = defaults.string(forKey: Self.modeKey),
                  let mode = InstallTransportMode(rawValue: raw) else { return .automatic }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Self.modeKey)
            onChange?()
        }
    }

    var isOTAServerRunning: Bool { ota.isRunning }
    var otaManifestURL: URL? { ota.manifestURL }
    var otaInstallURL: URL? { ota.installURL }
    var onChange: (() -> Void)?

    init(device: DeviceInstallPort?,
         ota: OTAInstaller,
         initialMode: InstallTransportMode? = nil,
         defaults: UserDefaults = .standard,
         journal: DeliveryAttemptJournal? = nil,
         opener: @escaping (URL) async -> Bool = { await UIApplication.shared.open($0) }) {
        self.device = device
        self.ota = ota
        self.defaults = defaults
        self.journal = journal ?? DeliveryAttemptJournal.shared
        self.opener = opener
        if let initialMode {
            defaults.set(initialMode.rawValue, forKey: Self.modeKey)
        }
        ota.onChange = { [weak self] in
            Task { @MainActor [weak self] in self?.onChange?() }
        }
    }

    func stopOTA() {
        ota.stop()
    }

    // swiftlint:disable:next function_parameter_count
    func deliver(signedIPA: URL, bundleID: String, version: String, displayName: String,
                 requireTunnel: Bool, progress: @escaping (DeliveryProgress) -> Void) async throws -> DeliveryOutcome {
        let mode = transportMode
        // A hard tunnel requirement (local provisioning, explicit tunnel route)
        // always wins over the user's transport preference: OTA cannot carry
        // those packages, so falling back would only fail later in installd.
        if requireTunnel || mode == .pairingTunnel {
            return try await deliverViaTunnel(signedIPA: signedIPA, bundleID: bundleID,
                                              version: version, progress: progress, fellBack: false)
        }
        if mode == .loopbackOTA {
            return try await deliverViaOTA(signedIPA: signedIPA, bundleID: bundleID,
                                           version: version, displayName: displayName,
                                           progress: progress, fellBack: false)
        }
        // Automatic: tunnel first when it looks ready, OTA otherwise.
        if let device, device.isTunnelAvailable, device.isPaired {
            do {
                return try await deliverViaTunnel(signedIPA: signedIPA, bundleID: bundleID,
                                                  version: version, progress: progress, fellBack: false)
            } catch let error as DeviceInstallError {
                switch error {
                case .outcomeUnknown, .busy:
                    // Ambiguous or contended: never double-deliver.
                    throw error
                case .unavailable, .notPaired, .preflightFailure:
                    return try await deliverViaOTA(signedIPA: signedIPA, bundleID: bundleID,
                                                   version: version, displayName: displayName,
                                                   progress: progress, fellBack: true)
                }
            }
        }
        return try await deliverViaOTA(signedIPA: signedIPA, bundleID: bundleID,
                                       version: version, displayName: displayName,
                                       progress: progress, fellBack: true)
    }

    // MARK: - Tunnel path

    private func deliverViaTunnel(signedIPA: URL, bundleID: String, version: String,
                                  progress: @escaping (DeliveryProgress) -> Void,
                                  fellBack: Bool) async throws -> DeliveryOutcome {
        let attempt = try journal.begin(bundleID: bundleID, version: version,
                                        ipaURL: signedIPA, channel: .pairedDevice)
        defer { journal.finishInMemory(attempt.id) }
        try journal.transition(attempt.id, to: .devicePending)
        guard let device else {
            try? journal.transition(attempt.id, to: .failedBeforeDispatch)
            throw DeviceInstallError.unavailable
        }
        do {
            try await device.install(signedIPA: signedIPA) { percent, stage in
                progress(DeliveryProgress(fraction: Double(percent) / 100, stage: stage))
            }
            try? journal.transition(attempt.id, to: .transportReported)
            return DeliveryOutcome(
                channel: .pairedDevice,
                message: "The device transport reported completion. Check the Home Screen and launch the app; this is not an installation receipt.",
                fellBackFromTunnel: fellBack
            )
        } catch {
            if let installError = error as? DeviceInstallError {
                switch installError {
                case .unavailable, .notPaired, .busy, .preflightFailure:
                    try? journal.transition(attempt.id, to: .failedBeforeDispatch)
                case .outcomeUnknown:
                    try? journal.transition(attempt.id, to: .outcomeUnknown)
                }
            } else {
                try? journal.transition(attempt.id, to: .outcomeUnknown)
            }
            throw error
        }
    }

    // MARK: - Loopback OTA path

    // swiftlint:disable:next function_parameter_count
    private func deliverViaOTA(signedIPA: URL, bundleID: String, version: String,
                               displayName: String,
                               progress: @escaping (DeliveryProgress) -> Void,
                               fellBack: Bool) async throws -> DeliveryOutcome {
        let attempt = try journal.begin(bundleID: bundleID, version: version,
                                        ipaURL: signedIPA, channel: .overTheAir)
        defer { journal.finishInMemory(attempt.id) }
        do {
            progress(DeliveryProgress(fraction: 0.1, stage: "Preparing loopback OTA server"))
            ota.serve(ipa: signedIPA, bundleID: bundleID, version: version, title: displayName, icon: nil)
            try await ota.start()
            guard let installURL = ota.installURL else {
                try? journal.transition(attempt.id, to: .failedBeforeDispatch)
                throw OTAError.listenerFailed
            }
            progress(DeliveryProgress(fraction: 0.5, stage: "OTA manifest ready"))
            guard await opener(installURL) else {
                try? journal.transition(attempt.id, to: .failedBeforeDispatch)
                throw OTAError.installPromptRefused
            }
            try? journal.transition(attempt.id, to: .awaitingUserConfirmation)
            progress(DeliveryProgress(fraction: 1, stage: "Waiting for iOS install confirmation"))
            let message = fellBack
                ? "The pairing tunnel was unavailable, so installation was requested over loopback OTA for \(displayName). Confirm the iOS prompt and check the Home Screen."
                : "Installation requested for \(displayName). Confirm the iOS prompt and check the Home Screen."
            return DeliveryOutcome(channel: .overTheAir, message: message, fellBackFromTunnel: fellBack)
        } catch {
            if error is OTAError {
                try? journal.transition(attempt.id, to: .failedBeforeDispatch)
            } else {
                try? journal.transition(attempt.id, to: .outcomeUnknown)
            }
            throw error
        }
    }
}
