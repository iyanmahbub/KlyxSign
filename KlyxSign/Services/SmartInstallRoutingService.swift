//
//  SmartInstallRoutingService.swift
//  KlyxSign/Services
//
//  `InstallRoutingPort` adapter wrapping `SmartInstallRouter` and `IPAPreflightPort`
//  so `App/KlyxRootView.swift` routes IPA inspection through `KlyxShared` ports.
//

import Foundation
import KlyxShared

@MainActor
final class SmartInstallRoutingService: InstallRoutingPort {
    private let preflight: IPAPreflightPort
    private let defaults: UserDefaults
    private static let preferenceKey = "com.klyxsign.installRoutePreference.v1"

    var preference: InstallRoutePreference {
        get {
            guard let raw = defaults.string(forKey: Self.preferenceKey),
                  let preference = InstallRoutePreference(rawValue: raw) else { return .smartRoute }
            return preference
        }
        set { defaults.set(newValue.rawValue, forKey: Self.preferenceKey) }
    }

    init(preflight: IPAPreflightPort, defaults: UserDefaults = .standard) {
        self.preflight = preflight
        self.defaults = defaults
    }

    func evaluate(ipa: URL, requireTunnel: Bool) async throws -> RouteDecision {
        let selectedPreference = preference
        let (plan, input) = try await Task.detached(priority: .userInitiated) {
            try SmartInstallRouter.plan(for: ipa, preference: selectedPreference)
        }.value
        let preflightReport = try? await preflight.audit(ipa: input)
        return RouteDecision(
            mode: plan.mode == .container ? .container : .springboard,
            input: input,
            requireTunnel: requireTunnel,
            displayName: plan.displayName,
            bundleID: plan.bundleID,
            version: plan.version,
            hasPush: plan.hasPush,
            hasExtensions: plan.hasExtensions,
            reasons: plan.reasons,
            preflight: preflightReport
        )
    }
}
