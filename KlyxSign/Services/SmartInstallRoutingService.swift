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
    /// How imported IPAs should be treated by default. Smart Route keeps the
    /// bundle-layout heuristic; the other two force a route regardless of what the
    /// inspection found (the user can still flip the per-attempt toggles in the sheet).
    private let rulesProvider: @MainActor () -> KlyxSigningRules

    init(preflight: IPAPreflightPort,
         rulesProvider: @escaping @MainActor () -> KlyxSigningRules = { .default }) {
        self.preflight = preflight
        self.rulesProvider = rulesProvider
    }

    func evaluate(ipa: URL, requireTunnel: Bool) async throws -> RouteDecision {
        let (plan, input) = try await Task.detached(priority: .userInitiated) {
            try SmartInstallRouter.plan(for: ipa)
        }.value
        let rules = rulesProvider()
        let effectiveMode: InstallPlan.Mode
        switch rules.defaultRoute {
        case .smart: effectiveMode = plan.mode
        case .homeScreen: effectiveMode = .springboard
        case .guestRuntime: effectiveMode = .container
        }
        let preflightReport = try? await preflight.audit(ipa: input)
        return RouteDecision(
            mode: effectiveMode == .container ? .container : .springboard,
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
