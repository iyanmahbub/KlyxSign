//
//  IPAReviewPipelineSheet.swift
//  KlyxSign/Features/Library
//
//  Confirms SmartInstallRouter's decision, displays the Pre-Flight IPA Audit Card
//  before signing or registering a guest, supports per-attempt working-copy
//  stripping overrides, and offers one-tap recovery buttons on signing conflicts.
//
//  Dependency-free on purpose (Foundation + SwiftUI): the sheet receives plain
//  closures (`IPAReviewActions`) from the composition layer, so it can be
//  previewed in isolation and the arch checker has nothing to catch.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

/// The mode-specific work, supplied by the composition layer (KlyxRootView).
/// Closures, not protocols: the sheet is a leaf view and needs no substitution.
struct IPAReviewActions {
    /// Unpacks the IPA and registers the guest; returns an outcome line.
    var addToContainers: (ReviewedIPA) async throws -> String
    /// Signs and installs to SpringBoard; `onProgress` reports (fraction 0...1, stage).
    var signAndInstall: (ArchiveSignRequest, _ onProgress: @escaping (Double, String) -> Void) async throws -> String
}

struct IPAReviewPipelineSheet: View {
    let plan: RouteDecision
    let actions: IPAReviewActions

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var deps: DependencyContainer
    @EnvironmentObject var workspace: KlyxWorkspace
    @State var running = false
    @State var thinning = false
    @State var outcome: String?
    @State var failureDiagnostic: SigningDiagnostic?
    @State var failureDetails = ""
    @State var preflight: IPAPreflightReport?
    @State var loadingPreflight = false
    @State var overrides = SigningOverrides.none
    @State var installOnDevice = false
    @State var highlightIdentityPicker = false
    @State var cloneEnabled = false
    @State var customBundleID = ""
    @State var selectedArchitecture = "arm64"
    @State var thinningError: String?

    var deviceRoute: Bool { plan.requireTunnel || plan.mode == .springboard || installOnDevice }
    var activeReport: IPAPreflightReport? { preflight ?? plan.preflight }
    var isEncrypted: Bool { activeReport?.encryption.isEncrypted == true }
    var cloneBundleIDIsValid: Bool {
        BundleIdentifierRules.isValid(customBundleID)
            && customBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(plan.bundleID) != .orderedSame
    }

    var body: some View {
        NavigationStack {
            List {
                appSummarySection
                if deviceRoute {
                    if highlightIdentityPicker {
                        Label("Select a different signing identity — the pre-flight audit refreshes with the new selection.",
                              systemImage: "person.badge.key")
                            .font(.callout)
                            .foregroundStyle(SemanticColor.warning.color)
                    }
                    SigningIdentityPickerSection(disabled: running || thinning) {
                        highlightIdentityPicker = false
                        Task { await reloadPreflight() }
                    }
                }
                preflightSection
                if deviceRoute { cloneSection }
                if activeReport != nil { thinningSection }
                deliverySection
                transportSection
                capabilitiesSection
                tunnelAvailabilitySection
                fallbackSection
                pipelineSection
                readinessSection
                recoveryAndOutcomeSection
            }
            .navigationTitle("IPA X-Ray, Preflight & OneView Pipeline")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                // Seed per-attempt strip overrides from the user's IPA & Signing Rules
                // (Settings → IPA & Signing Rules). Only seeds empty defaults, so a
                // sheet restored after reconfiguration keeps the user's last choices.
                if overrides.isEmpty {
                    let rules = deps.signingRules.rules
                    overrides.stripWatchApp = rules.stripWatchDefault
                    overrides.stripAppExtensions = rules.stripExtensionsDefault
                    overrides.stripAppGroups = rules.stripAppGroupsDefault
                }
                if customBundleID.isEmpty { customBundleID = plan.bundleID + ".clone" }
                if let report = activeReport {
                    selectedArchitecture = preferredArchitecture(from: report.architectures)
                }
            }
            .onChange(of: activeReport?.architectures ?? []) { architectures in
                if !architectures.isEmpty {
                    selectedArchitecture = preferredArchitecture(from: architectures)
                }
            }
            .onChange(of: cloneEnabled) { enabled in
                if enabled && customBundleID.isEmpty { customBundleID = plan.bundleID + ".clone" }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(running || thinning)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(thinning ? "Thinning…" : (running ? "Working…" : actionTitle)) {
                        deps.feedback.impact()
                        Task { await start(using: overrides) }
                    }
                    .disabled(isPrimaryDisabled)
                }
            }
            .task {
                await deps.certificateTrust.refreshIfNeeded()
                await loadPreflightIfNeeded()
            }
        }
        .interactiveDismissDisabled(running || thinning)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

}

struct CapabilityRow: View {
    let title: String
    let present: Bool

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Image(systemName: present ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(present ? Color.orange : Color.secondary)
        }
    }
}
