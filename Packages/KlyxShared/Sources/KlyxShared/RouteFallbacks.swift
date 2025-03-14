//
//  RouteFallbacks.swift
//  KlyxShared
//
//  Pure planning for the fallback actions the Smart Routing sheet offers when
//  preflight findings or route conditions block the primary install path.
//  Foundation value types only: the sheet executes each action through its
//  existing closures and ports; this file only decides what to suggest, in
//  what order, and why. Keeping the policy here makes every fallback rule
//  unit-testable without a device, a network, or a SwiftUI host.
//
//  Hard rule encoded here: an app that was routed to SpringBoard because it
//  needs push notifications or app extensions must NEVER be offered the
//  container fallback — inside a container those features silently fail.
//

import Foundation

/// The observable state the fallback planner reasons about. Deliberately
/// narrower than any adapter: features describe conditions, not services.
public struct RouteFallbackContext: Equatable, Hashable, Sendable {
    /// Whether the paired-device tunnel is available in this build.
    public var tunnelAvailable: Bool
    /// The currently selected delivery transport.
    public var transportMode: InstallTransportMode
    /// Whether a signing identity is selected and usable right now.
    public var signingReady: Bool
    /// How many signing identities are available (alternate-identity hints need 2+).
    public var identityCount: Int
    /// Working-copy overrides already applied for this attempt.
    public var overrides: SigningOverrides
    /// Whether the user opted a container-eligible app into Home Screen install.
    public var prefersDeviceInstall: Bool

    public init(tunnelAvailable: Bool,
                transportMode: InstallTransportMode,
                signingReady: Bool,
                identityCount: Int,
                overrides: SigningOverrides = .none,
                prefersDeviceInstall: Bool = false) {
        self.tunnelAvailable = tunnelAvailable
        self.transportMode = transportMode
        self.signingReady = signingReady
        self.identityCount = identityCount
        self.overrides = overrides
        self.prefersDeviceInstall = prefersDeviceInstall
    }
}

/// One one-tap fallback the sheet can offer. Closures stay in the view layer;
/// each case is a suggestion, not a command.
public enum RouteFallbackAction: Identifiable, Equatable, Hashable, Sendable {
    /// Move delivery to a transport that does not need the pairing tunnel.
    case switchTransport(InstallTransportMode)
    /// Fall back from Home Screen install to registering a container guest.
    case useContainerRoute
    /// Re-pick the signing identity (a different profile may grant what is missing).
    case selectDifferentIdentity
    /// Apply every suggested working-copy strip and run the install.
    case applySuggestedOverrides
    /// Apply one working-copy strip and run the install.
    case stripComponents(SigningOverrideAction)
    /// Re-run the pre-flight audit (it did not load, or conditions changed).
    case recheckRoute

    public var id: String {
        switch self {
        case .switchTransport(let mode): return "switchTransport.\(mode.rawValue)"
        case .useContainerRoute: return "useContainerRoute"
        case .selectDifferentIdentity: return "selectDifferentIdentity"
        case .applySuggestedOverrides: return "applySuggestedOverrides"
        case .stripComponents(let action): return "stripComponents.\(action.rawValue)"
        case .recheckRoute: return "recheckRoute"
        }
    }

    public var buttonTitle: String {
        switch self {
        case .switchTransport(let mode):
            return "Deliver via \(mode.title)"
        case .useContainerRoute:
            return "Add to Containers Instead"
        case .selectDifferentIdentity:
            return "Choose a Different Signing Identity"
        case .applySuggestedOverrides:
            return "Strip Suggested Components & Run"
        case .stripComponents(let action):
            return action.buttonTitle
        case .recheckRoute:
            return "Re-Run Pre-Flight Audit"
        }
    }

    public var detail: String {
        switch self {
        case .switchTransport(let mode):
            return "The pairing tunnel is unavailable. \(mode.summary)"
        case .useContainerRoute:
            return "Register the app as a container guest without provisioning. "
                + "Apps that rely on push notifications or widgets need SpringBoard and cannot use this route."
        case .selectDifferentIdentity:
            return "The selected identity cannot cover this app's requirements. "
                + "Another imported certificate or Apple ID identity may grant the missing entitlements; the audit updates with the new selection."
        case .applySuggestedOverrides:
            return "Applies every suggested working-copy strip and starts the install attempt with the result. The imported IPA is never modified."
        case .stripComponents(let action):
            return action.warningNote
        case .recheckRoute:
            return "The audit did not load. Inspect the binary, entitlements, and profile again before signing."
        }
    }

    public var systemImage: String {
        switch self {
        case .switchTransport: return "antenna.radiowaves.left.and.right"
        case .useContainerRoute: return "shippingbox"
        case .selectDifferentIdentity: return "person.badge.key"
        case .applySuggestedOverrides: return "scissors.badge.ellipsis"
        case .stripComponents: return "scissors"
        case .recheckRoute: return "arrow.clockwise"
        }
    }
}

/// Decides which fallbacks the Smart Routing sheet should surface.
public enum RouteFallbackPlanner {

    /// Fallbacks for one routing decision, most-helpful first:
    /// transport recovery → route change → identity change → working-copy
    /// strips → re-audit. A FairPlay-encrypted binary short-circuits to no
    /// fallback at all: nothing here can un-encrypt a binary.
    public static func fallbacks(for plan: RouteDecision,
                                 report: IPAPreflightReport?,
                                 context: RouteFallbackContext) -> [RouteFallbackAction] {
        if report?.encryption.isEncrypted == true {
            return []
        }
        // Without an audit there is nothing to route on: offer only the re-audit,
        // never a transport switch or strip based on a guess.
        if report == nil {
            return [.recheckRoute]
        }

        let deviceRoute = plan.requireTunnel || plan.mode == .springboard || context.prefersDeviceInstall
        var actions: [RouteFallbackAction] = []

        if deviceRoute {
            if !context.tunnelAvailable, context.transportMode == .pairingTunnel {
                actions.append(.switchTransport(.loopbackOTA))
            }
            if !context.signingReady, plan.mode == .container {
                actions.append(.useContainerRoute)
            }
            if let report {
                appendIdentityAndStripActions(&actions, report: report, context: context)
            }
        }

        return actions
    }

    private static func appendIdentityAndStripActions(_ actions: inout [RouteFallbackAction],
                                                      report: IPAPreflightReport,
                                                      context: RouteFallbackContext) {
        let compatibility = report.certificateCompatibility
        if compatibility.status != .pass, context.identityCount > 1 {
            actions.append(.selectDifferentIdentity)
        }

        guard report.isSignable else { return }
        let unapplied = report.suggestedOverrides.filter { !context.overrides.contains($0) }
        if unapplied.count >= 2 {
            actions.append(.applySuggestedOverrides)
        }
        for action in unapplied {
            actions.append(.stripComponents(action))
        }
    }
}
