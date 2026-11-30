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
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @State private var running = false
    @State private var thinning = false
    @State private var outcome: String?
    @State private var failureDiagnostic: SigningDiagnostic?
    @State private var failureDetails = ""
    @State private var preflight: IPAPreflightReport?
    @State private var loadingPreflight = false
    @State private var overrides = SigningOverrides.none
    @State private var installOnDevice = false
    @State private var highlightIdentityPicker = false
    @State private var cloneEnabled = false
    @State private var customBundleID = ""
    @State private var selectedArchitecture = "arm64"
    @State private var thinningError: String?

    private var deviceRoute: Bool { plan.requireTunnel || plan.mode == .springboard || installOnDevice }
    private var activeReport: IPAPreflightReport? { preflight ?? plan.preflight }
    private var isEncrypted: Bool { activeReport?.encryption.isEncrypted == true }
    private var cloneBundleIDIsValid: Bool {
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
                    running: running || thinning,
                    signingReady: deps.signing.isReady && deps.signing.selectedID != nil,
                    overrides: $overrides,
                    onOneTapRetry: retryWithOverride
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

    private var cloneSection: some View {
        Section {
            Toggle("Install as a separate clone", isOn: $cloneEnabled)
                .disabled(running || thinning)
            if cloneEnabled {
                TextField("New bundle identifier", text: $customBundleID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
                    .disabled(running || thinning)

                if !BundleIdentifierRules.isValid(customBundleID) {
                    Label("Use at least two dot-separated components with letters, numbers or hyphens.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(SemanticColor.warning.color)
                } else if !cloneBundleIDIsValid {
                    Label("The clone identifier must differ from the source app.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(SemanticColor.warning.color)
                }

                Text("The selected profile is checked against this new identifier during signing. The preflight compatibility row above describes the source app’s original ID.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("Clone & install")
        } footer: {
            Text("A clone is a separate SpringBoard app. Push, App Groups, extensions and other entitlements still depend on what the selected profile grants.")
        }
    }

    @ViewBuilder
    private var thinningSection: some View {
        if let report = activeReport, !report.architectures.isEmpty {
            Section("Universal binary thinning") {
                Picker("Keep architecture", selection: $selectedArchitecture) {
                    ForEach(report.architectures, id: \.self) { architecture in
                        Text(architecture).tag(architecture)
                    }
                }
                .disabled(running || thinning)

                Text(isEncrypted
                     ? "Thinning is not decryption. A FairPlay-encrypted executable remains blocked and cannot be signed through this flow."
                     : "Creates a separate IPA, retains one matching Mach-O slice, removes invalidated bundle seals and embedded profiles, then sends the copy back through IPA X-Ray. The source file is never changed.")
                    .font(.caption)
                    .foregroundStyle(isEncrypted ? SemanticColor.critical.color : .secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    Task { await createThinCopy() }
                } label: {
                    HStack {
                        if thinning { ProgressView().controlSize(.small) }
                        Label(thinning ? "Creating thin copy…" : "Create thin IPA copy",
                              systemImage: "scissors")
                    }
                }
                .disabled(running || thinning || isEncrypted || !report.architectures.contains(selectedArchitecture))

                if let thinningError {
                    Text(thinningError)
                        .font(.footnote)
                        .foregroundStyle(SemanticColor.critical.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } footer: {
                Text("Every Mach-O file must contain the selected architecture. If any framework or extension does not, thinning stops without publishing a partial archive. The generated copy must be reviewed and signed again.")
            }
        }
    }

    private var pipelineSection: some View {
        Section {
            OneViewPipelineContent()
                .padding(.vertical, 4)
        } header: {
            Text("OneView Pipeline")
        }
    }

    private func retryWithOverride(_ action: SigningOverrideAction) {
        guard !running, !thinning else { return }
        deps.feedback.impact()
        let updated = overrides.enabling(action)
        overrides = updated
        Task { await start(using: updated) }
    }

    private func performDiagnosticAction(_ action: SigningDiagnosticAction) {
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

    private func installPipelineRetryHandler(for request: ArchiveSignRequest?) {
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

    private var deliverySection: some View {
        Section("Delivery") {
            if plan.mode == .container && !plan.requireTunnel {
                Toggle("Sign and install on the Home Screen", isOn: $installOnDevice)
                    .disabled(running || thinning)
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
            .disabled(running || thinning)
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
        RouteFallbackSection(actions: fallbackActions, running: running || thinning) { action in
            performFallback(action)
        }
    }

    private func performFallback(_ action: RouteFallbackAction) {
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
        if let failureDiagnostic {
            Section("Diagnostic Error Coach") {
                SigningDiagnosticCoach(
                    diagnostic: failureDiagnostic,
                    technicalDetails: failureDetails,
                    transcript: deps.pipeline.logTranscript(),
                    onAction: performDiagnosticAction
                )
                .padding(.vertical, 4)
            }
        } else if let outcome {
            Section {
                Text(outcome)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var isPrimaryDisabled: Bool {
        if running || thinning || isEncrypted { return true }
        if cloneEnabled && !cloneBundleIDIsValid { return true }
        if deviceRoute && !deps.signing.isReady { return true }
        return false
    }

    private var actionTitle: String {
        if !deviceRoute { return "Add to Containers" }
        return cloneEnabled ? "Clone & Install" : "Sign & Install"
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

    private func preferredArchitecture(from architectures: [String]) -> String {
        architectures.contains("arm64") ? "arm64" : (architectures.first ?? "arm64")
    }

    private func createThinCopy() async {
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

    private func start(using activeOverrides: SigningOverrides, forceContainer: Bool = false) async {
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
