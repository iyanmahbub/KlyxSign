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

    init(preflight: IPAPreflightPort) {
        self.preflight = preflight
    }

    func evaluate(ipa: URL, requireTunnel: Bool) async throws -> RouteDecision {
        let (plan, input) = try await Task.detached(priority: .userInitiated) {
            try SmartInstallRouter.plan(for: ipa)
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
