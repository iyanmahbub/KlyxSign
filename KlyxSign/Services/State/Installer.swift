//
//  Installer.swift
//  KlyxSign/Services/State
//
//  First-party install dispatcher bridging `SignedApp` records to paired
//  Lockdown/AFC delivery or loopback `itms-services://` OTA installation.
//

import Foundation
import KlyxShared
import UIKit

@MainActor
enum Installer {

    static var pairedDelivery: ((URL, @escaping (Int, String) -> Void) async throws -> Void)?
    private static let fallbackOTA = LoopbackOTAServer()

    static func usesPairing(_ record: SignedApp, state: AppState) -> Bool {
        record.localProvision
    }

    static func install(_ record: SignedApp, state: AppState) async throws -> Bool {
        let ipaURL = state.ipaURL(record)
        guard FileManager.default.fileExists(atPath: ipaURL.path) else {
            throw KlyxSignError("Signed IPA file is missing at \(ipaURL.lastPathComponent).")
        }

        if usesPairing(record, state: state) {
            guard let pairedDelivery else {
                throw DeviceInstallError.unavailable
            }
            try await pairedDelivery(ipaURL) { _, _ in }
            return true
        }

        fallbackOTA.serve(
            ipa: ipaURL,
            bundleID: record.bundleID,
            version: record.version,
            title: record.name,
            icon: nil
        )
        try await fallbackOTA.start()
        if let installURL = fallbackOTA.installURL {
            _ = await UIApplication.shared.open(installURL)
        }
        return false
    }
}
