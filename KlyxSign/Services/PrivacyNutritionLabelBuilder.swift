// SPDX-License-Identifier: AGPL-3.0-or-later
// Derives the pre-flight Privacy Nutrition Label from a candidate IPA's Info.plist,
// UIBackgroundModes and entitlements. Split out of IPAPreflightService to keep both
// types under the file/type length ceilings.

import Foundation
import KlyxShared

/// Pure construction of `PrivacyNutritionLabel`; tests feed fixture dictionaries.
nonisolated enum PrivacyNutritionLabelBuilder {
    /// One Info.plist key (or background mode) and the label entry it maps to.
    nonisolated private struct LabelSeed {
        let key: String
        let title: String
        let systemImage: String
    }

    /// Usage-description plist keys and the label entries they map to.
    nonisolated private static let usageDescriptions: [LabelSeed] = [
        LabelSeed(key: "NSCameraUsageDescription", title: "Camera", systemImage: "camera.fill"),
        LabelSeed(key: "NSMicrophoneUsageDescription", title: "Microphone", systemImage: "mic.fill"),
        LabelSeed(key: "NSPhotoLibraryUsageDescription", title: "Photo Library", systemImage: "photo.on.rectangle"),
        LabelSeed(key: "NSPhotoLibraryAddUsageDescription", title: "Photo Library (add)", systemImage: "photo.badge.plus"),
        LabelSeed(key: "NSLocationWhenInUseUsageDescription", title: "Location", systemImage: "location.fill"),
        LabelSeed(key: "NSLocationAlwaysUsageDescription", title: "Always-on Location", systemImage: "location.circle.fill"),
        LabelSeed(key: "NSLocationAlwaysAndWhenInUseUsageDescription", title: "Always-on Location", systemImage: "location.circle.fill"),
        LabelSeed(key: "NSLocalNetworkUsageDescription", title: "Local Network", systemImage: "network"),
        LabelSeed(key: "NSUserTrackingUsageDescription", title: "Tracking (IDFA)", systemImage: "link.circle"),
        LabelSeed(key: "NSContactsUsageDescription", title: "Contacts", systemImage: "person.crop.circle"),
        LabelSeed(key: "NSCalendarsUsageDescription", title: "Calendars", systemImage: "calendar"),
        LabelSeed(key: "NSCalendarsFullAccessUsageDescription", title: "Calendars", systemImage: "calendar"),
        LabelSeed(key: "NSRemindersUsageDescription", title: "Reminders", systemImage: "checklist"),
        LabelSeed(key: "NSSpeechRecognitionUsageDescription", title: "Speech Recognition", systemImage: "waveform"),
        LabelSeed(key: "NSFaceIDUsageDescription", title: "Face ID", systemImage: "faceid"),
        LabelSeed(key: "NSBluetoothAlwaysUsageDescription", title: "Bluetooth", systemImage: "dot.radiowaves.left.and.right"),
        LabelSeed(key: "NSBluetoothPeripheralUsageDescription", title: "Bluetooth", systemImage: "dot.radiowaves.left.and.right"),
        LabelSeed(key: "NSMotionUsageDescription", title: "Motion & Fitness", systemImage: "figure.walk"),
        LabelSeed(key: "NSHealthShareUsageDescription", title: "Health (read)", systemImage: "heart.fill"),
        LabelSeed(key: "NSHealthUpdateUsageDescription", title: "Health (write)", systemImage: "heart.fill"),
        LabelSeed(key: "NSHomeKitUsageDescription", title: "HomeKit", systemImage: "house.fill"),
        LabelSeed(key: "NSSiriUsageDescription", title: "Siri", systemImage: "sparkles"),
        LabelSeed(key: "NSDocumentsFolderUsageDescription", title: "Documents", systemImage: "doc.fill"),
        LabelSeed(key: "NSDownloadsFolderUsageDescription", title: "Downloads", systemImage: "arrow.down.circle.fill"),
        LabelSeed(key: "NSFileProviderDomainUsageDescription", title: "File Provider", systemImage: "folder.badge.gearshape")]

    /// UIBackgroundModes values and the label entries they map to.
    nonisolated private static let backgroundModeEntries: [LabelSeed] = [
        LabelSeed(key: "audio", title: "BG Audio", systemImage: "waveform.badge.mic"),
        LabelSeed(key: "remote-notification", title: "Push", systemImage: "bell.badge.fill"),
        LabelSeed(key: "fetch", title: "Background Fetch", systemImage: "arrow.clockwise.icloud"),
        LabelSeed(key: "processing", title: "Background Processing", systemImage: "gearshape.2"),
        LabelSeed(key: "bluetooth-central", title: "Bluetooth LE", systemImage: "dot.radiowaves.left.and.right"),
        LabelSeed(key: "voip", title: "Voice over IP", systemImage: "phone.badge.waveform"),
        LabelSeed(key: "external-accessory", title: "External Accessory", systemImage: "cable.connector"),
        LabelSeed(key: "nearby-interaction", title: "Nearby Interaction", systemImage: "dot.radiowaves.up.forward"),
        LabelSeed(key: "location", title: "Background Location", systemImage: "location.fill"),
        LabelSeed(key: "airplay", title: "AirPlay", systemImage: "airplayvideo")]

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
        for descriptor in backgroundModeEntries where modes.contains(descriptor.key) {
            add(key: "UIBackgroundModes.\(descriptor.key)",
                title: descriptor.title,
                detail: "Declared in UIBackgroundModes (\(descriptor.key)).",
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
