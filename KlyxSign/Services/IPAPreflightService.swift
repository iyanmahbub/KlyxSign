//
//  IPAPreflightService.swift
//  KlyxSign/Services
//
//  Structured Pre-Flight IPA Audit adapter (`IPAPreflightPort`).
//
//  Combines pure Mach-O encryption/architecture inspection (`MachOInspector`), nested
//  target discovery (`.appex`, `Watch/`, `com.apple.security.application-groups`), and
//  selected certificate/profile compatibility checks before signing or guest import.
//

import Foundation
import KlyxShared

struct SigningProfileSelection {
    var certificateNickname: String?
    var teamID: String
    var certificateExpiresAt: Date?
    var profilePlist: [String: Any]?
    var deviceUDID: String
    var isAppleIDCertificate: Bool
    var appleIDRegisteredDevices: [String]
}

@MainActor
final class IPAPreflightService: IPAPreflightPort {

    private let stateProvider: () -> AppState

    init(stateProvider: @escaping () -> AppState = { AppState.shared }) {
        self.stateProvider = stateProvider
    }

    func audit(ipa: ReviewedIPA) async throws -> IPAPreflightReport {
        let selection = currentSelection()
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let size = (try? fm.attributesOfItem(atPath: ipa.url.path)[.size]) as? Int64 ?? 0
            let work = KlyxPaths.work.appendingPathComponent("preflight-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: work) }

            let tree = work.appendingPathComponent("review", isDirectory: true)
            _ = try ArchiveSnapshot.extract(ipa.url, into: tree, expected: ipa.sha256)
            let appBundle = try SmartInstallRouter.rootApp(in: tree)
            return try Self.inspectAppBundle(appBundle, packageSizeBytes: size, selection: selection)
        }.value
    }

    /// Reads the currently selected signing identity/profile snapshot on the MainActor.
    func currentSelection() -> SigningProfileSelection? {
        let state = stateProvider()
        guard let selectedID = state.settings.selectedCertificate,
              let cert = state.certificates.first(where: { $0.id == selectedID && $0.ocsp != .revoked }) else {
            return nil
        }
        let profilePlist: [String: Any]?
        if !cert.fromAppleID, let files = state.certificateFiles(cert) {
            profilePlist = ProfileLensService.peelPlist(from: files.profile)
        } else {
            profilePlist = nil
        }
        return SigningProfileSelection(
            certificateNickname: cert.nickname,
            teamID: cert.profile.teamID,
            certificateExpiresAt: cert.expires,
            profilePlist: profilePlist,
            deviceUDID: state.settings.udid,
            isAppleIDCertificate: cert.fromAppleID,
            appleIDRegisteredDevices: cert.profile.devices
        )
    }

    // MARK: - Pure / filesystem-injectable inspection

    nonisolated static func inspectAppBundle(_ appBundle: URL,
                                             packageSizeBytes: Int64,
                                             selection: SigningProfileSelection?,
                                             now: Date = Date()) throws -> IPAPreflightReport {
        let plistURL = appBundle.appendingPathComponent("Info.plist")
        guard let plistData = try? Data(contentsOf: plistURL),
              let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any] else {
            throw SayoError("The app bundle has no readable Info.plist.")
        }

        let bundleID = (plist["CFBundleIdentifier"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown"
        let displayName = (plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String)
            ?? bundleID
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? ""
        let minimumOS = plist["MinimumOSVersion"] as? String ?? ""
        let executableName = plist["CFBundleExecutable"] as? String ?? ""

        let mainResult = inspectMainExecutable(in: appBundle, executableName: executableName)
        let encryption = encryptionSummary(
            in: appBundle,
            executableName: executableName,
            mainResult: mainResult
        )
        let nested = NestedTargetsInventory(
            appExtensions: listAppExtensions(in: appBundle),
            watchApps: listWatchApps(in: appBundle),
            appGroups: declaredAppGroups(in: appBundle, mainInspection: mainResult)
        )
        let entitlements = entitlementsPlist(in: appBundle)
        let privacy = privacyLabel(plist: plist, entitlements: entitlements)
        let compatibility = evaluateCompatibility(
            bundleID: bundleID,
            requestedAppGroups: nested.appGroups,
            selection: selection,
            now: now
        )

        return IPAPreflightReport(
            displayName: displayName,
            bundleID: bundleID,
            version: version,
            minimumOS: minimumOS,
            packageSizeBytes: packageSizeBytes,
            architectures: mainResult.architectures,
            encryption: encryption,
            nestedTargets: nested,
            certificateCompatibility: compatibility,
            privacy: privacy
        )
    }

    nonisolated static func declaredAppGroups(in appBundle: URL,
                                              mainInspection: MachOInspectionResult? = nil) -> [String] {
        var groups = Set<String>()

        if let mainInspection {
            groups.formUnion(mainInspection.embeddedAppGroups)
        } else if let plistData = try? Data(contentsOf: appBundle.appendingPathComponent("Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any],
                  let executableName = plist["CFBundleExecutable"] as? String, !executableName.isEmpty {
            let result = inspectMainExecutable(in: appBundle, executableName: executableName)
            groups.formUnion(result.embeddedAppGroups)
        }

        let xcentURL = appBundle.appendingPathComponent("archived-expanded-entitlements.xcent")
        groups.formUnion(appGroups(fromEntitlementsPlist: xcentURL))

        let fm = FileManager.default
        if let rootEntries = try? fm.contentsOfDirectory(at: appBundle, includingPropertiesForKeys: nil) {
            for entry in rootEntries where entry.pathExtension.lowercased() == "entitlements" {
                groups.formUnion(appGroups(fromEntitlementsPlist: entry))
            }
        }

        let embeddedProfile = appBundle.appendingPathComponent("embedded.mobileprovision")
        if let blob = try? Data(contentsOf: embeddedProfile),
           let profile = ProfileLensService.peelPlist(from: blob),
           let entitlements = profile["Entitlements"] as? [String: Any],
           let profileGroups = entitlements["com.apple.security.application-groups"] as? [String] {
            groups.formUnion(profileGroups)
        }

        return groups.sorted()
    }

    nonisolated static func evaluateCompatibility(bundleID: String,
                                                  requestedAppGroups: [String],
                                                  selection: SigningProfileSelection?,
                                                  now: Date = Date()) -> CertificateCompatibilityReport {
        guard let selection else {
            return CertificateCompatibilityReport(
                hasSelectedCertificate: false,
                certificateNickname: nil,
                profileName: nil,
                bundleIDMatches: false,
                deviceUDIDIncluded: false,
                isExpired: false,
                expiresAt: nil,
                grantedAppGroups: [],
                missingAppGroups: requestedAppGroups.sorted(),
                issues: ["No signing certificate selected in Certificates."]
            )
        }

        if selection.isAppleIDCertificate && selection.profilePlist == nil {
            return evaluateAppleIDCompatibility(
                requestedAppGroups: requestedAppGroups,
                selection: selection,
                now: now
            )
        }

        return evaluateExplicitProfileCompatibility(
            bundleID: bundleID,
            requestedAppGroups: requestedAppGroups,
            selection: selection,
            now: now
        )
    }

    nonisolated static func appGroupMatches(requested: String, granted: [String]) -> Bool {
        for pattern in granted {
            if pattern == requested || pattern == "*" { return true }
            if pattern.hasSuffix(".*") {
                let prefix = String(pattern.dropLast())
                if requested.hasPrefix(prefix) && requested.count >= pattern.count {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Private helpers

    nonisolated private static func evaluateAppleIDCompatibility(
        requestedAppGroups: [String],
        selection: SigningProfileSelection,
        now: Date
    ) -> CertificateCompatibilityReport {
        let expiresAt = selection.certificateExpiresAt
        let isExpired = expiresAt.map { $0 <= now } ?? false
        let trimmedUDID = selection.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let udidIncluded = !trimmedUDID.isEmpty && (
            selection.appleIDRegisteredDevices.isEmpty
                || selection.appleIDRegisteredDevices.contains { $0.caseInsensitiveCompare(trimmedUDID) == .orderedSame }
        )
        let missing = requestedAppGroups.sorted()
        var issues: [String] = []
        if isExpired {
            issues.append("The selected Apple ID certificate has expired.")
        }
        if !udidIncluded {
            issues.append("Set your target device UDID in Certificates / Apple ID settings.")
        }
        if !missing.isEmpty {
            issues.append("Apple ID profiles do not grant third-party App Groups (\(missing.joined(separator: ", "))).")
        }
        return CertificateCompatibilityReport(
            hasSelectedCertificate: true,
            certificateNickname: selection.certificateNickname,
            profileName: "Apple ID Team Profile",
            bundleIDMatches: true,
            deviceUDIDIncluded: udidIncluded,
            isExpired: isExpired,
            expiresAt: expiresAt,
            grantedAppGroups: [],
            missingAppGroups: missing,
            issues: issues
        )
    }

    nonisolated private static func evaluateExplicitProfileCompatibility(
        bundleID: String,
        requestedAppGroups: [String],
        selection: SigningProfileSelection,
        now: Date
    ) -> CertificateCompatibilityReport {
        guard let profile = selection.profilePlist else {
            return CertificateCompatibilityReport(
                hasSelectedCertificate: true,
                certificateNickname: selection.certificateNickname,
                profileName: nil,
                bundleIDMatches: false,
                deviceUDIDIncluded: false,
                isExpired: true,
                expiresAt: selection.certificateExpiresAt,
                grantedAppGroups: [],
                missingAppGroups: requestedAppGroups.sorted(),
                issues: ["The selected certificate's provisioning profile could not be read."]
            )
        }

        let profileName = profile["Name"] as? String
        let profileExpiry = profile["ExpirationDate"] as? Date
        let expiresAt = [selection.certificateExpiresAt, profileExpiry].compactMap { $0 }.min()
        let isExpired = expiresAt.map { $0 <= now } ?? false
        let effectiveTeam = (profile["TeamIdentifier"] as? [String])?.first ?? selection.teamID
        let entitlements = (profile["Entitlements"] as? [String: Any]) ?? [:]
        let appIDPattern = entitlements["application-identifier"] as? String ?? ""
        let bundleIDMatches = !effectiveTeam.isEmpty && !appIDPattern.isEmpty
            && ProfileTarget.matches(pattern: appIDPattern, identifier: "\(effectiveTeam).\(bundleID)")

        let provisionsAll = (profile["ProvisionsAllDevices"] as? Bool) == true
        let trimmedUDID = selection.deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
        let devices = (profile["ProvisionedDevices"] as? [String]) ?? []
        let udidIncluded = provisionsAll || (
            !trimmedUDID.isEmpty && devices.contains { $0.caseInsensitiveCompare(trimmedUDID) == .orderedSame }
        )

        let grantedGroups = ((entitlements["com.apple.security.application-groups"] as? [String]) ?? []).sorted()
        let missingGroups = requestedAppGroups
            .filter { !appGroupMatches(requested: $0, granted: grantedGroups) }
            .sorted()

        var issues: [String] = []
        if isExpired { issues.append("The selected certificate or provisioning profile has expired.") }
        if !bundleIDMatches { issues.append("Profile App ID (\(appIDPattern)) does not cover \(bundleID).") }
        if !udidIncluded { issues.append("Target device UDID is missing or not provisioned in this profile.") }
        if !missingGroups.isEmpty {
            issues.append("Profile does not grant App Groups: \(missingGroups.joined(separator: ", ")).")
        }

        return CertificateCompatibilityReport(
            hasSelectedCertificate: true,
            certificateNickname: selection.certificateNickname,
            profileName: profileName,
            bundleIDMatches: bundleIDMatches,
            deviceUDIDIncluded: udidIncluded,
            isExpired: isExpired,
            expiresAt: expiresAt,
            grantedAppGroups: grantedGroups,
            missingAppGroups: missingGroups,
            issues: issues
        )
    }

    nonisolated private static func inspectMainExecutable(in appBundle: URL,
                                                          executableName: String) -> MachOInspectionResult {
        guard !executableName.isEmpty,
              !executableName.contains("/"),
              !executableName.contains("\\") else {
            return MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
        }
        let binaryURL = appBundle.appendingPathComponent(executableName)
        return (try? MachOInspector.inspect(url: binaryURL))
            ?? MachOInspectionResult(architectures: [], isEncrypted: false, cryptIDs: [], embeddedAppGroups: [])
    }

    nonisolated private static func encryptionSummary(in appBundle: URL,
                                                      executableName: String,
                                                      mainResult: MachOInspectionResult) -> BinaryEncryptionSummary {
        let displayExe = executableName.isEmpty ? appBundle.lastPathComponent : executableName
        if mainResult.isEncrypted {
            return BinaryEncryptionSummary(
                isEncrypted: true,
                cryptIDs: mainResult.cryptIDs,
                executableName: displayExe
            )
        }

        let fm = FileManager.default
        let nestedFolders = ["Frameworks", "PlugIns", "Extensions"]
        for folder in nestedFolders {
            let dir = appBundle.appendingPathComponent(folder, isDirectory: true)
            guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                let ext = item.pathExtension.lowercased()
                guard ext == "framework" || ext == "appex" else { continue }
                guard let infoData = try? Data(contentsOf: item.appendingPathComponent("Info.plist")),
                      let info = try? PropertyListSerialization.propertyList(from: infoData, format: nil) as? [String: Any],
                      let nestedExe = info["CFBundleExecutable"] as? String, !nestedExe.isEmpty,
                      !nestedExe.contains("/"), !nestedExe.contains("\\") else { continue }
                let nestedBinary = item.appendingPathComponent(nestedExe)
                if let inspected = try? MachOInspector.inspect(url: nestedBinary), inspected.isEncrypted {
                    return BinaryEncryptionSummary(
                        isEncrypted: true,
                        cryptIDs: inspected.cryptIDs,
                        executableName: "\(item.lastPathComponent)/\(nestedExe)"
                    )
                }
            }
        }

        return BinaryEncryptionSummary(isEncrypted: false, cryptIDs: [], executableName: displayExe)
    }

    nonisolated private static func listAppExtensions(in appBundle: URL) -> [String] {
        let fm = FileManager.default
        var found: [String] = []
        for folder in ["PlugIns", "Extensions"] {
            let dir = appBundle.appendingPathComponent(folder, isDirectory: true)
            let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            for item in items where item.pathExtension.lowercased() == "appex" {
                found.append("\(folder)/\(item.lastPathComponent)")
            }
        }
        return found.sorted()
    }

    nonisolated private static func listWatchApps(in appBundle: URL) -> [String] {
        let fm = FileManager.default
        let dir = appBundle.appendingPathComponent("Watch", isDirectory: true)
        let items = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items
            .filter { $0.pathExtension.lowercased() == "app" }
            .map { "Watch/\($0.lastPathComponent)" }
            .sorted()
    }

    nonisolated private static func appGroups(fromEntitlementsPlist url: URL) -> [String] {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let groups = plist["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
    }

    /// Reads `archived-expanded-entitlements.xcent` when present. This is a plain
    /// plist in IPAs produced by Xcode's archive pipeline; absence is normal for
    /// ad-hoc packages, so an empty dictionary is the honest default.
    nonisolated static func entitlementsPlist(in appBundle: URL) -> [String: Any] {
        let xcentURL = appBundle.appendingPathComponent("archived-expanded-entitlements.xcent")
        guard let data = try? Data(contentsOf: xcentURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return [:]
        }
        return plist
    }

    // MARK: - Privacy Nutrition Label

    /// Usage-description plist keys and the label entries they map to.
    nonisolated private static let usageDescriptions: [(key: String, title: String, systemImage: String)] = [
        ("NSCameraUsageDescription", "Camera", "camera.fill"),
        ("NSMicrophoneUsageDescription", "Microphone", "mic.fill"),
        ("NSPhotoLibraryUsageDescription", "Photo Library", "photo.on.rectangle"),
        ("NSPhotoLibraryAddUsageDescription", "Photo Library (add)", "photo.badge.plus"),
        ("NSLocationWhenInUseUsageDescription", "Location", "location.fill"),
        ("NSLocationAlwaysUsageDescription", "Always-on Location", "location.circle.fill"),
        ("NSLocationAlwaysAndWhenInUseUsageDescription", "Always-on Location", "location.circle.fill"),
        ("NSLocalNetworkUsageDescription", "Local Network", "network"),
        ("NSUserTrackingUsageDescription", "Tracking (IDFA)", "link.circle"),
        ("NSContactsUsageDescription", "Contacts", "person.crop.circle"),
        ("NSCalendarsUsageDescription", "Calendars", "calendar"),
        ("NSCalendarsFullAccessUsageDescription", "Calendars", "calendar"),
        ("NSRemindersUsageDescription", "Reminders", "checklist"),
        ("NSSpeechRecognitionUsageDescription", "Speech Recognition", "waveform"),
        ("NSFaceIDUsageDescription", "Face ID", "faceid"),
        ("NSBluetoothAlwaysUsageDescription", "Bluetooth", "dot.radiowaves.left.and.right"),
        ("NSBluetoothPeripheralUsageDescription", "Bluetooth", "dot.radiowaves.left.and.right"),
        ("NSMotionUsageDescription", "Motion & Fitness", "figure.walk"),
        ("NSHealthShareUsageDescription", "Health (read)", "heart.fill"),
        ("NSHealthUpdateUsageDescription", "Health (write)", "heart.fill"),
        ("NSHomeKitUsageDescription", "HomeKit", "house.fill"),
        ("NSSiriUsageDescription", "Siri", "sparkles"),
        ("NSDocumentsFolderUsageDescription", "Documents", "doc.fill"),
        ("NSDownloadsFolderUsageDescription", "Downloads", "arrow.down.circle.fill"),
        ("NSFileProviderDomainUsageDescription", "File Provider", "folder.badge.gearshape"),
    ]

    /// UIBackgroundModes values and the label entries they map to.
    nonisolated private static let backgroundModeEntries: [(mode: String, title: String, systemImage: String)] = [
        ("audio", "BG Audio", "waveform.badge.mic"),
        ("remote-notification", "Push", "bell.badge.fill"),
        ("fetch", "Background Fetch", "arrow.clockwise.icloud"),
        ("processing", "Background Processing", "gearshape.2"),
        ("bluetooth-central", "Bluetooth LE", "dot.radiowaves.left.and.right"),
        ("voip", "Voice over IP", "phone.badge.waveform"),
        ("external-accessory", "External Accessory", "cable.connector"),
        ("nearby-interaction", "Nearby Interaction", "dot.radiowaves.up.forward"),
        ("location", "Background Location", "location.fill"),
        ("airplay", "AirPlay", "airplayvideo"),
    ]

    /// Builds the label. Pure: tests feed it fixture dictionaries.
    nonisolated static func privacyLabel(plist: [String: Any], entitlements: [String: Any]) -> PrivacyNutritionLabel {
        var entries: [PrivacyNutritionEntry] = []
        var seen = Set<String>()

        func add(key: String, title: String, detail: String, systemImage: String, source: String) {
            guard seen.insert(key).inserted else { return }
            entries.append(PrivacyNutritionEntry(key: key,
                                                 title: title,
                                                 detail: Self.clip(detail),
                                                 systemImage: systemImage,
                                                 source: source))
        }

        for descriptor in usageDescriptions {
            if let raw = plist[descriptor.key] as? String {
                let detail = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                add(key: descriptor.key,
                    title: descriptor.title,
                    detail: detail.isEmpty ? "Declared without a description string." : detail,
                    systemImage: descriptor.systemImage,
                    source: "Info.plist")
            }
        }

        let modes = (plist["UIBackgroundModes"] as? [String])?.map { $0.lowercased() } ?? []
        for descriptor in backgroundModeEntries where modes.contains(descriptor.mode) {
            add(key: "UIBackgroundModes.\(descriptor.mode)",
                title: descriptor.title,
                detail: "Declared in UIBackgroundModes (\(descriptor.mode)).",
                systemImage: descriptor.systemImage,
                source: "UIBackgroundModes")
        }

        if let aps = entitlements["com.apple.developer.aps-environment"] as? String {
            add(key: "entitlement.aps-environment",
                title: "Push",
                detail: "Apple Push Notifications entitlement (aps-environment = \(aps)).",
                systemImage: "bell.badge.fill",
                source: "Entitlements")
        } else if entitlements["com.apple.developer.aps-environment"] != nil {
            add(key: "entitlement.aps-environment",
                title: "Push",
                detail: "Apple Push Notifications entitlement (aps-environment).",
                systemImage: "bell.badge.fill",
                source: "Entitlements")
        }
        if let icloud = entitlements["com.apple.developer.icloud-container-identifiers"] as? [String], !icloud.isEmpty {
            add(key: "entitlement.icloud",
                title: "iCloud",
                detail: "iCloud containers: \(icloud.joined(separator: ", ")).",
                systemImage: "icloud.fill",
                source: "Entitlements")
        } else if entitlements["com.apple.developer.ubiquity-container-identifiers"] != nil {
            add(key: "entitlement.icloud.ubiquity",
                title: "iCloud",
                detail: "Ubiquitous (iCloud Drive) containers declared.",
                systemImage: "icloud.fill",
                source: "Entitlements")
        }
        if let groups = entitlements["com.apple.security.application-groups"] as? [String], !groups.isEmpty {
            add(key: "entitlement.application-groups",
                title: "App Groups",
                detail: groups.joined(separator: ", "),
                systemImage: "square.grid.2x2.fill",
                source: "Entitlements")
        }
        if entitlements["com.apple.developer.healthkit"] != nil {
            add(key: "entitlement.healthkit",
                title: "Health",
                detail: "HealthKit entitlement declared.",
                systemImage: "heart.fill",
                source: "Entitlements")
        }
        if let domains = entitlements["com.apple.developer.associated-domains"] as? [String], !domains.isEmpty {
            add(key: "entitlement.associated-domains",
                title: "Associated Domains",
                detail: domains.joined(separator: ", "),
                systemImage: "link",
                source: "Entitlements")
        }

        let order = ["Camera", "Microphone", "Photo Library", "Photo Library (add)", "Location",
                     "Always-on Location", "Local Network", "Push", "iCloud",
                     "App Groups", "Health", "Health (read)", "Health (write)",
                     "BG Audio", "Tracking (IDFA)", "Face ID", "Bluetooth"]
        entries.sort { lhs, rhs in
            let li = order.firstIndex(of: lhs.title) ?? order.count
            let ri = order.firstIndex(of: rhs.title) ?? order.count
            if li != ri { return li < ri }
            return lhs.title < rhs.title
        }
        return PrivacyNutritionLabel(entries: entries, backgroundModes: modes)
    }

    nonisolated private static func clip(_ detail: String) -> String {
        let limit = 220
        let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= limit { return trimmed }
        return String(trimmed.prefix(limit - 1)) + "…"
    }
}
