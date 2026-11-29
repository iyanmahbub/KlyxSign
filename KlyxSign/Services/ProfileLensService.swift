//
//  ProfileLensService.swift
//  KlyxSign
//
//  The "look inside" lens: two small, pure inspectors for the artifacts the
//  sideloading ecosystem keeps shipping tools for (IPALens, ipatool, pyzule,
//  zsign all lead with them):
//
//    * an app bundle's Info.plist -> what the IPA actually is;
//    * a .mobileprovision blob -> who signed for what, and until when.
//
//  Both are value-in / value-out. No file system, no engine symbol: the adapter
//  is Foundation only, which is what lets `KlyxSignTests` drive it with fixture
//  bytes instead of a device. `SmartInstallRouter` consults it before routing so
//  the plan can carry a real provisioning note rather than a guess.
//
//  The provisioning peel: a .mobileprovision is a CMS SignedData blob whose
//  encapsulated content is the profile's XML plist, stored verbatim. Scanning
//  for the `<?xml` prolog and the closing `</plist>` is the standard way every
//  tool in the ecosystem reads one without pulling in a CMS parser.
//

import Foundation
import KlyxShared

/// Implements the lens ports for the router and, later, the feature layer.
final class ProfileLensService: IPAInspecting {

    /// Reduces an Info.plist to the metadata every consumer asks for first.
    func summary(fromInfoPlist data: Data) -> IPAMetadataSummary? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any] else {
            return nil
        }
        let bundleID = plist["CFBundleIdentifier"] as? String ?? "unknown"
        let displayName = ((plist["CFBundleDisplayName"] as? String)
            ?? (plist["CFBundleName"] as? String))
            ?? bundleID
        let version = (plist["CFBundleShortVersionString"] as? String)
            ?? (plist["CFBundleVersion"] as? String)
            ?? ""
        let minimumOS = plist["MinimumOSVersion"] as? String ?? ""
        let required = (plist["LSRequiresIPhoneOS"] as? Bool) ?? false
        var deviceFamilies: [String] = []
        for entry in (plist["UIDeviceFamily"] as? [Any]) ?? [] {
            if let family = entry as? Int {
                deviceFamilies.append(String(family))
            }
        }
        return IPAMetadataSummary(
            bundleID: bundleID,
            displayName: displayName,
            version: version,
            minimumOS: minimumOS,
            requiresiPhone: required,
            deviceFamilies: deviceFamilies)
    }

    /// Peels the XML plist out of a .mobileprovision CMS blob and summarises it.
    func summary(fromProvisioning blob: Data) -> ProvisioningSummary? {
        guard let plist = Self.peelPlist(from: blob) else {
            return nil
        }
        let entitlements = (plist["Entitlements"] as? [String: Any]) ?? [:]
        return ProvisioningSummary(
            name: plist["Name"] as? String ?? "",
            teamName: (plist["TeamName"] as? String)
                ?? (plist["TeamIdentifier"] as? [String])?.first
                ?? "",
            appIDName: plist["AppIDName"] as? String ?? "",
            entitlementKeys: entitlements.keys.sorted(),
            expiresAt: (plist["ExpirationDate"] as? Date)
                ?? (plist["ExpirationDate"] as? String).flatMap { ProfileLensService.date(from: $0) })
    }

    // MARK: - Peel

    /// Finds the encapsulated XML plist inside a CMS blob. Returns nil when the
    /// blob carries none -- a corrupt or truncated profile, not a crash.
    static func peelPlist(from blob: Data) -> [String: Any]? {
        let prolog = Data("<?xml".utf8)
        let epilog = Data("</plist>".utf8)
        guard let start = blob.range(of: prolog)?.lowerBound,
              let end = blob.range(of: epilog, in: start..<blob.endIndex)?.upperBound else {
            return nil
        }
        let xml = blob.subdata(in: start..<end)
        return (try? PropertyListSerialization.propertyList(from: xml, format: nil))
            as? [String: Any]
    }

    private static func date(from string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        return formatter.date(from: string)
    }
}
