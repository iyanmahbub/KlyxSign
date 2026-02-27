//
//  IPAReviewPipelineSheet+Actions.swift
//  KlyxSign/Features/Library
//
//  Recovery actions and asynchronous operations for the IPA review pipeline.
//

import Foundation
import KlyxShared
import SwiftUI

extension IPAReviewPipelineSheet {
    func retryWithOverride(_ action: SigningOverrideAction) {
        guard !running, !thinning else { return }
        deps.feedback.impact()
        let updated = overrides.enabling(action)
        overrides = updated
        Task { await start(using: updated) }
    }

    func performDiagnosticAction(_ action: SigningDiagnosticAction) {
        guard !running, !thinning else { return }
        deps.feedback.selection()
        switch action {
        case .retry:
            Task { await start(using: overrides) }
        case .inspectAgain:
            let currentURL = plan.input.url
            workspace.dismissActiveSheet(dependencies: deps, discardStagedInput: false)
            Task { @MainActor in
                await Task.yield()
                workspace.evaluate(currentURL, requireTunnel: plan.requireTunnel, dependencies: deps)
            }
        case .chooseIdentity:
            highlightIdentityPicker = true
            Task { await reloadPreflight() }
        case .changeTransport:
            let current = deps.appDelivery.transportMode
            if current == .loopbackOTA {
                deps.appDelivery.transportMode = deps.deviceInstall?.isTunnelAvailable == true ? .pairingTunnel : .automatic
            } else {
                deps.appDelivery.transportMode = .loopbackOTA
            }
        case .openAppleAccountSettings:
            workspace.dismissActiveSheet(dependencies: deps, discardStagedInput: false)
            workspace.tab = .settings
        case .stripExtensions:
            retryWithOverride(.stripAppExtensions)
        case .stripWatchApp:
            retryWithOverride(.stripWatchApp)
        case .stripAppGroups:
            retryWithOverride(.stripAppGroups)
        }
    }

    func installPipelineRetryHandler(for request: ArchiveSignRequest?) {
        if let request {
            let retry = actions.signAndInstall
            deps.pipeline.retryHandler = {
                Task { @MainActor in
                    do {
                        _ = try await retry(request) { _, _ in }
                    } catch {
                        // The regular install funnel publishes the detailed failure.
                    }
                }
            }
        } else {
            let retry = actions.addToContainers
            let input = plan.input
            deps.pipeline.retryHandler = {
                Task { @MainActor in
                    do {
                        _ = try await retry(input)
                    } catch {
                        // The regular container-import funnel publishes the failure.
                    }
                }
            }
        }
    }

    func performFallback(_ action: RouteFallbackAction) {
        guard !running, !thinning else { return }
        deps.feedback.selection()
        switch action {
        case .switchTransport(let mode):
            deps.appDelivery.transportMode = mode
        case .useContainerRoute:
            installOnDevice = false
            Task { await start(using: overrides, forceContainer: true) }
        case .selectDifferentIdentity:
            highlightIdentityPicker = true
        case .applySuggestedOverrides:
            var updated = overrides
            for suggested in activeReport?.suggestedOverrides ?? [] {
                updated.enable(suggested)
            }
            overrides = updated
            Task { await start(using: updated) }
        case .stripComponents(let strip):
            retryWithOverride(strip)
        case .recheckRoute:
            Task { await reloadPreflight() }
        }
    }

    func loadPreflightIfNeeded() async {
        guard preflight == nil, plan.preflight == nil else { return }
        await reloadPreflight()
    }

    func reloadPreflight() async {
        loadingPreflight = true
        defer { loadingPreflight = false }
        preflight = try? await deps.ipaPreflight.audit(ipa: plan.input)
    }

    func preferredArchitecture(from architectures: [String]) -> String {
        architectures.contains("arm64") ? "arm64" : (architectures.first ?? "arm64")
    }

    func createThinCopy() async {
        guard !thinning, !running, !selectedArchitecture.isEmpty else { return }
        thinning = true
        thinningError = nil
        defer { thinning = false }
        do {
            let report = try await deps.ipaThinning.thin(input: plan.input, retaining: selectedArchitecture)
            deps.feedback.impact()
            workspace.dismissActiveSheet(dependencies: deps)
            Task { @MainActor in
                await Task.yield()
                workspace.evaluate(report.outputURL, requireTunnel: plan.requireTunnel, dependencies: deps)
            }
        } catch {
            thinningError = error.localizedDescription
            deps.feedback.impact()
        }
    }

    func start(using activeOverrides: SigningOverrides, forceContainer: Bool = false) async {
        guard !running, !thinning else { return }
        running = true
        failureDiagnostic = nil
        failureDetails = ""
        outcome = nil
        defer { running = false }

        do {
            if forceContainer || !deviceRoute {
                installPipelineRetryHandler(for: nil)
                outcome = try await actions.addToContainers(plan.input)
                deps.pipeline.retryHandler = nil
            } else {
                guard let selectedID = deps.signing.selectedID else {
                    let note = deps.signing.readinessNote
                    outcome = note
                    failureDetails = note
                    failureDiagnostic = SigningDiagnosticPlanner.diagnose(message: note)
                    return
                }
                let cloneID = cloneEnabled
                    ? customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                    : nil
                guard !cloneEnabled || cloneBundleIDIsValid else {
                    let note = "Enter a valid, different bundle identifier before creating a clone."
                    outcome = note
                    failureDetails = note
                    failureDiagnostic = SigningDiagnosticPlanner.diagnose(message: note)
                    return
                }
                let request = ArchiveSignRequest(
                    input: plan.input,
                    expectedBundleID: plan.bundleID,
                    certificateID: selectedID,
                    overrides: activeOverrides,
                    customBundleID: cloneID
                )
                installPipelineRetryHandler(for: request)
                outcome = try await actions.signAndInstall(request) { _, _ in }
            }
        } catch let recovery as SigningRecoveryError {
            outcome = recovery.localizedDescription
            failureDetails = recovery.localizedDescription
            failureDiagnostic = SigningDiagnosticPlanner.diagnose(recovery)
        } catch {
            outcome = error.localizedDescription
            failureDetails = error.localizedDescription
            failureDiagnostic = SigningDiagnosticPlanner.diagnose(message: error.localizedDescription)
        }
    }
}
