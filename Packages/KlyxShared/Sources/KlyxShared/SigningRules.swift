//
//  SigningRules.swift
//  KlyxShared
//
//  User preferences for "how should an imported IPA be treated by default?"
//  Smart Route defers to the router heuristic; Home Screen forces the
//  SpringBoard path; Guest Runtime forces container registration. The three
//  strip toggles seed the per-attempt working-copy overrides and Safe Mode
//  Guard toggles the global tweak-injection bypass.
//
//  Foundation-only value types; persistence lives in
//  `Services/SigningRulesService` behind `SigningRulesPort`.
//

import Foundation

/// Which delivery route the app prefers when Smart Routing runs.
public enum KlyxDefaultRoute: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case smart, homeScreen, guestRuntime

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smart: return "Smart Route"
        case .homeScreen: return "Home Screen"
        case .guestRuntime: return "Guest Runtime"
        }
    }

    public var detail: String {
        switch self {
        case .smart:
            return "Inspect the bundle and pick the best route (push/extension apps need the Home Screen)."
        case .homeScreen:
            return "Always sign and install to the device. Requires a signing identity."
        case .guestRuntime:
            return "Always register as a KlyxSubstrate guest. No provisioning required."
        }
    }

    public var systemImage: String {
        switch self {
        case .smart: return "wand.and.stars"
        case .homeScreen: return "apps.iphone"
        case .guestRuntime: return "shippingbox"
        }
    }
}

/// Persisted signing-rule preferences. Every field maps onto a behaviour the
/// app actually honours: the default route seeds the routing sheet's toggles,
/// the strip toggles seed the working-copy overrides, Safe Mode Guard flips
/// the global tweak bypass, and post-install cleanup deletes the staged copy.
public struct KlyxSigningRules: Codable, Equatable, Sendable {
    public var defaultRoute: KlyxDefaultRoute
    public var stripWatchDefault: Bool
    public var stripExtensionsDefault: Bool
    public var stripAppGroupsDefault: Bool
    public var safeModeGuard: Bool
    public var deleteStagedAfterInstall: Bool

    public init(defaultRoute: KlyxDefaultRoute = .smart,
                stripWatchDefault: Bool = false,
                stripExtensionsDefault: Bool = false,
                stripAppGroupsDefault: Bool = false,
                safeModeGuard: Bool = true,
                deleteStagedAfterInstall: Bool = false) {
        self.defaultRoute = defaultRoute
        self.stripWatchDefault = stripWatchDefault
        self.stripExtensionsDefault = stripExtensionsDefault
        self.stripAppGroupsDefault = stripAppGroupsDefault
        self.safeModeGuard = safeModeGuard
        self.deleteStagedAfterInstall = deleteStagedAfterInstall
    }

    public static let `default` = KlyxSigningRules()
}
