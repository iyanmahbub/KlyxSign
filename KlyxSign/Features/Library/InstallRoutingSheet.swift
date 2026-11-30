//
//  InstallRoutingSheet.swift
//  KlyxSign/Features/Library
//
//  Confirms SmartInstallRouter's decision, displays the Pre-Flight IPA Audit Card
//  before signing or registering a guest, supports per-attempt working-copy
//  stripping overrides, and offers one-tap recovery buttons on signing conflicts.
//
//  Dependency-free on purpose (Foundation + SwiftUI): the sheet receives plain
//  closures (`InstallActions`) from the composition layer, so it can be
//  previewed in isolation and the arch checker has nothing to catch.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

/// The mode-specific work, supplied by the composition layer (KlyxRootView).
/// Closures, not protocols: the sheet is a leaf view and needs no substitution.
struct InstallActions {
    /// Unpacks the IPA and registers the guest; returns an outcome line.
    var addToContainers: (ReviewedIPA) async throws -> String
    /// Signs and installs to SpringBoard; `onProgress` reports (fraction 0...1, stage).
    var signAndInstall: (ArchiveSignRequest, _ onProgress: @escaping (Double, String) -> Void) async throws -> String
}

struct InstallRoutingSheet: View {
    let plan: RouteDecision
    let actions: InstallActions

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer
    @State private var running = false
    @State private var progress: Double?
    @State private var progressStage: String?
    @State private var outcome: String?
    @State private var recoveryError: SigningRecoveryError?
    @State private var preflight: IPAPreflightReport?
    @State private var loadingPreflight = false
    @State private var overrides = SigningOverrides.none
    @State private var installOnDevice = false
    @State private var highlightIdentityPicker = false

    private var deviceRoute: Bool { plan.requireTunnel || plan.mode == .springboard || installOnDevice }
    private var activeReport: IPAPreflightReport? { preflight ?? plan.preflight }
    private var isEncrypted: Bool { activeReport?.encryption.isEncrypted == true }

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
                    SigningIdentityPickerSection(disabled: running) {
                        highlightIdentityPicker = false
                        Task { await reloadPreflight() }
                    }
                }
                preflightSection
                deliverySection
                transportSection
                capabilitiesSection
                tunnelAvailabilitySection
                fallbackSection
                progressSection
                readinessSection
                recoveryAndOutcomeSection
            }
            .navigationTitle("Install")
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
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }.disabled(running)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(running ? "Working…" : actionTitle) {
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
        .interactiveDismissDisabled(running)
    }

    private var appSummarySection: some View {
        Section {
            LabeledContent("App", value: plan.displayName)
            LabeledContent("Bundle ID", value: plan.bundleID)
            if !plan.version.isEmpty {
                LabeledContent("Version", value: plan.version)
            }
            if plan.requireTunnel {
                LabeledContent("Delivery", value: "Paired device")
            }
            LabeledContent("Detected mode") {
                Text(plan.mode.title)
                    .fontWeight(.semibold)
                    .foregroundStyle((plan.mode == .container ? SemanticColor.positive : .warning).color)
            }
        }
    }

    @ViewBuilder
    private var preflightSection: some View {
        Section {
            if let report = activeReport {
                IPAPreflightAuditCard(
                    report: report,
                    deviceRoute: deviceRoute,
                    running: running,
                    overrides: $overrides,
                    onOneTapRetry: { action in
                        overrides.enable(action)
                        Task { await start(using: overrides) }
                    }
                )
            } else if loadingPreflight {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Inspecting binary, entitlements, and profile…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var deliverySection: some View {
        Section("Delivery") {
            if plan.mode == .container && !plan.requireTunnel {
                Toggle("Sign and install on the Home Screen", isOn: $installOnDevice)
                    .disabled(running)
            }
            Text(deviceRoute
                 ? "Sign with the selected identity, then request device installation."
                 : "Register the guest. Signing and any launch requirements are checked separately.")
            if !overrides.isEmpty && deviceRoute {
                Text("Active working-copy overrides will strip selected components without altering the imported IPA.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var transportSection: some View {
        Section("Delivery transport") {
            Picker("Transport", selection: Binding(
                get: { deps.appDelivery.transportMode },
                set: { deps.appDelivery.transportMode = $0 }
            )) {
                ForEach(InstallTransportMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            .disabled(running)
            Text(deps.appDelivery.transportMode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if deps.appDelivery.isOTAServerRunning {
                LabeledContent("OTA server") {
                    Text("Running on 127.0.0.1")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let manifest = deps.appDelivery.otaManifestURL {
                    LabeledContent("Manifest") {
                        Text(manifest.absoluteString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var capabilitiesSection: some View {
        Section("Detected capabilities") {
            CapabilityRow(title: "Push notifications", present: plan.hasPush)
            CapabilityRow(title: "App extensions / widgets", present: plan.hasExtensions)
        }
    }

    @ViewBuilder
    private var tunnelAvailabilitySection: some View {
        if deviceRoute && deps.deviceInstall?.isTunnelAvailable != true {
            Section("Install route availability") {
                Label("Pairing tunnel unavailable in this build", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(SemanticColor.warning.color)
                Text("Over-the-air installation may still work with a compatible profile and install-method setting. Free Apple ID profiles or forced tunnel routes may fail.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Preflight fallback actions (policy lives in KlyxShared)

    private var fallbackContext: RouteFallbackContext {
        RouteFallbackContext(
            tunnelAvailable: deps.deviceInstall?.isTunnelAvailable == true,
            transportMode: deps.appDelivery.transportMode,
            signingReady: deps.signing.isReady && deps.signing.selectedID != nil,
            identityCount: deps.certificates.certificates().count,
            overrides: overrides,
            prefersDeviceInstall: installOnDevice
        )
    }

    private var fallbackActions: [RouteFallbackAction] {
        RouteFallbackPlanner.fallbacks(for: plan, report: activeReport, context: fallbackContext)
    }

    private var fallbackSection: some View {
        RouteFallbackSection(actions: fallbackActions, running: running) { action in
            performFallback(action)
        }
    }

    private func performFallback(_ action: RouteFallbackAction) {
        switch action {
        case .switchTransport(let mode):
            deps.appDelivery.transportMode = mode
        case .useContainerRoute:
            installOnDevice = false
            Task { await start(using: overrides, forceContainer: true) }
        case .selectDifferentIdentity:
            highlightIdentityPicker = true
        case .applySuggestedOverrides:
            for suggested in activeReport?.suggestedOverrides ?? [] {
                overrides.enable(suggested)
            }
            Task { await start(using: overrides) }
        case .stripComponents(let strip):
            overrides.enable(strip)
            Task { await start(using: overrides) }
        case .recheckRoute:
            Task { await reloadPreflight() }
        }
    }

    @ViewBuilder
    private var progressSection: some View {
        if let progress {
            Section(deviceRoute ? "Signing & installing" : "Adding guest") {
                ProgressView(value: progress) {
                    Text("\(Int(progress * 100))%")
                }
                if let progressStage, !progressStage.isEmpty {
                    Text(progressStage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var readinessSection: some View {
        Section {
            Label(deps.signing.readinessNote,
                  systemImage: deps.signing.isReady ? "checkmark.seal" : "exclamationmark.triangle")
                .font(.callout)
                .foregroundStyle(deps.signing.isReady ? SemanticColor.neutral.color : SemanticColor.warning.color)
        }
    }

    @ViewBuilder
    private var recoveryAndOutcomeSection: some View {
        if let recoveryError {
            Section("Action needed") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(recoveryError.localizedDescription)
                        .font(.callout)
                        .foregroundStyle(SemanticColor.warning.color)
                        .fixedSize(horizontal: false, vertical: true)

                    if let action = recoveryError.recoveryAction {
                        Text(action.warningNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Button {
                            overrides.enable(action)
                            Task { await start(using: overrides) }
                        } label: {
                            Label(action.buttonTitle, systemImage: "scissors")
                                .font(.callout.weight(.semibold))
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(running)
                    }
                }
                .padding(.vertical, 2)
            }
        } else if let outcome {
            Section {
                Text(outcome)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var isPrimaryDisabled: Bool {
        if running || isEncrypted { return true }
        if deviceRoute && !deps.signing.isReady { return true }
        return false
    }

    private var actionTitle: String {
        deviceRoute ? "Sign & Install" : "Add to Containers"
    }

    private func loadPreflightIfNeeded() async {
        guard preflight == nil, plan.preflight == nil else { return }
        await reloadPreflight()
    }

    private func reloadPreflight() async {
        loadingPreflight = true
        defer { loadingPreflight = false }
        preflight = try? await deps.ipaPreflight.audit(ipa: plan.input)
    }

    private func start(using activeOverrides: SigningOverrides, forceContainer: Bool = false) async {
        running = true
        progress = 0
        recoveryError = nil
        outcome = nil
        defer {
            running = false
            progress = nil
            progressStage = nil
        }
        do {
            if forceContainer || !deviceRoute {
                outcome = try await actions.addToContainers(plan.input)
            } else {
                guard let selectedID = deps.signing.selectedID else {
                    outcome = deps.signing.readinessNote
                    return
                }
                let request = ArchiveSignRequest(
                    input: plan.input,
                    expectedBundleID: plan.bundleID,
                    certificateID: selectedID,
                    overrides: activeOverrides
                )
                outcome = try await actions.signAndInstall(request) { fraction, stage in
                    progress = fraction
                    progressStage = stage
                }
            }
        } catch let recovery as SigningRecoveryError {
            recoveryError = recovery
            outcome = recovery.localizedDescription
        } catch {
            outcome = error.localizedDescription
        }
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
