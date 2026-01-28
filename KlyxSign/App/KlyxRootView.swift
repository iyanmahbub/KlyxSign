//
//  KlyxRootView.swift
//  KlyxSign
//
//  The four-tab workspace. Tab selection is owned by KlyxWorkspace, not by
//  AppState.tab (4 tabs) or SharedModel.selectedTab (LiveContainer's own tabs),
//  so neither integrated view can fight the host for selection.
//
//  This file is also the single place the integrated environment is set up. The feature
//  tabs receive `DependencyContainer`; the screens it hands back (ScreenFactory) read
//  AppState / DataManager / LCAppSortManager, which is why those are injected here and
//  nowhere else.
//
//  Global chrome layered by this file:
//    * the themed background + accent tint from Appearance preferences,
//    * a persistent signing mini-player above the tab bar (tappable, expands the
//      OneView Pipeline sheet),
//    * the clipboard auto-detect banner,
//    * the `klyxsign://` deep links and the notifications features post
//      (`.klyxCodeScanned`, `.klyxTabRequested`, `.klyxCredentialHandoffRequested`).
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

enum WorkspaceSheet: Identifiable {
    case install(RouteDecision)
    case credentialHandoff(CredentialHandoffRoute)

    var id: UUID {
        switch self {
        case .install(let decision): return decision.id
        case .credentialHandoff(let request): return request.id
        }
    }
}

@MainActor
final class KlyxWorkspace: ObservableObject {
    static let shared = KlyxWorkspace()
    @Published var tab: KlyxTab = .discover
    /// Set when a file arrives from the Inbox/AirDrop and needs a routing decision.
    @Published var decision: RouteDecision?
    @Published var routerError: String?
    @Published private(set) var activeSheet: WorkspaceSheet?
    /// Live text shown in the transfer panel.
    @Published var transferURL: URL?
    private var inspecting = false
    private init() {}

    func presentCredentialHandoff(dependencies: DependencyContainer = .shared) {
        guard !inspecting else {
            routerError = "Finish reviewing the current IPA before opening a credential handoff."
            return
        }
        if case let .some(.install(route)) = activeSheet {
            dependencies.containers.discardStagedIPA(route.input.url)
            decision = nil
        }
        activeSheet = .credentialHandoff(CredentialHandoffRoute())
    }

    func dismissActiveSheet(dependencies: DependencyContainer = .shared,
                            discardStagedInput: Bool = true) {
        if case let .some(.install(route)) = activeSheet {
            if discardStagedInput {
                dependencies.containers.discardStagedIPA(route.input.url)
            }
            decision = nil
        }
        activeSheet = nil
    }

    /// Runs the router on an IPA and surfaces the result as a sheet.
    func evaluate(_ ipa: URL,
                  requireTunnel: Bool = false,
                  dependencies: DependencyContainer = .shared) {
        guard !inspecting, decision == nil, activeSheet == nil else {
            dependencies.containers.discardStagedIPA(ipa)
            routerError = "Finish the current review or credential handoff before opening another item."
            return
        }
        inspecting = true
        Task {
            defer { inspecting = false }
            routerError = nil
            do {
                let route = try await dependencies.installRouting.evaluate(
                    ipa: ipa,
                    requireTunnel: requireTunnel
                )
                decision = route
                activeSheet = .install(route)
                // Both routes surface in Containers: container guests in the Guest
                // Runtime list, SpringBoard installs in the Home Screen list.
                tab = .containers
            } catch {
                dependencies.containers.discardStagedIPA(ipa)
                routerError = error.localizedDescription
            }
        }
    }
}

struct KlyxRootView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @Environment(\.scenePhase) private var scenePhase

    @State private var appliedLaunchTab = false
    @State private var presentingPipeline = false

    private var appearance: KlyxAppearancePreferences { deps.appearance.preferences.validated() }

    var body: some View {
        ZStack {
            KlyxThemeBackground(theme: appearance.theme)
            tabBar
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    KlyxGlassContainer(spacing: KlyxTokens.Spacing.small) {
                        VStack(spacing: KlyxTokens.Spacing.small) {
                            if let offer = deps.clipboard.currentOffer {
                                ClipboardBanner(offer: offer)
                                    .environmentObject(deps)
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                            }
                            SigningMiniPlayer(canExpand: workspace.activeSheet == nil,
                                              onExpand: { presentingPipeline = true })
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, KlyxTokens.Spacing.small)
                    .padding(.bottom, KlyxTokens.Spacing.xSmall)
                    .animation(KlyxTokens.Motion.smooth, value: deps.clipboard.currentOffer)
                    .animation(KlyxTokens.Motion.smooth, value: deps.pipeline.isJobActive)
                    .animation(KlyxTokens.Motion.smooth, value: deps.pipeline.handoffReady)
                }
        }
        .tint(appearance.accent.color)
        .preferredColorScheme(preferredScheme)
        .sheet(item: Binding(
            get: { workspace.activeSheet },
            set: { newValue in
                if newValue == nil { workspace.dismissActiveSheet(dependencies: deps) }
            }
        )) { sheet in
            switch sheet {
            case .install(let decision):
            IPAReviewPipelineSheet(
                plan: decision,
                actions: IPAReviewActions(
                    addToContainers: { [weak dependencies = deps] input in
                        guard let dependencies else { throw CancellationError() }
                        // Container guests are signed at launch (GuestRuntimeStore does it
                        // before handing over); installing is unpack + register.
                        dependencies.report(job: .install, progress: 0, subject: decision.displayName)
                        do {
                            let guest = try await dependencies.containers.importGuest(from: input)
                            Self.cleanupStagedCopyIfEnabled(decision.input, dependencies: dependencies)
                            dependencies.pipeline.retryHandler = nil
                            dependencies.report(job: nil, progress: 1,
                                                subject: guest.displayName,
                                                status: "Completed — Added to Containers")
                            return "\(guest.displayName) was added. Open it from Containers to test launch."
                        } catch {
                            let detail = error.localizedDescription
                            dependencies.report(job: nil, progress: 1, subject: detail, status: "Failed: \(detail)")
                            throw error
                        }
                    },
                    signAndInstall: { [weak dependencies = deps] request, onProgress in
                        guard let dependencies else { throw CancellationError() }
                        dependencies.report(job: .sign, progress: 0, subject: decision.displayName)
                        let signed: SignedIPAArtifact
                        do {
                            signed = try await dependencies.signing.sign(request)
                        } catch {
                            let detail = error.localizedDescription
                            dependencies.report(job: nil, progress: 1, subject: detail, status: "Failed: \(detail)")
                            throw error
                        }
                        dependencies.report(job: .install, progress: 0, subject: decision.displayName)
                        dependencies.pipeline.retryHandler = { [weak dependencies] in
                            guard dependencies != nil else { return }
                            Task { @MainActor [weak dependencies] in
                                guard let dependencies else { return }
                                dependencies.report(job: .install, progress: 0, subject: decision.displayName,
                                                    status: "Retrying install")
                                do {
                                    let retryMessage = try await dependencies.springBoardInstall.install(
                                        signedIPA: signed,
                                        requireTunnel: decision.requireTunnel,
                                        device: dependencies.deviceInstall
                                    ) { percent, stage in
                                        let fraction = Double(percent) / 100
                                        if percent > 0 {
                                            dependencies.report(job: .install, progress: fraction,
                                                                subject: decision.displayName, status: stage)
                                        }
                                    }
                                    dependencies.report(job: nil, progress: 1, status: retryMessage)
                                    dependencies.pipeline.markHandoffReady(subject: decision.displayName)
                                    Self.cleanupStagedCopyIfEnabled(decision.input, dependencies: dependencies)
                                } catch {
                                    let detail = error.localizedDescription
                                    dependencies.report(job: nil, progress: 1, subject: detail,
                                                        status: "Failed: \(detail)")
                                }
                            }
                        }
                        do {
                            let message = try await dependencies.springBoardInstall.install(
                                signedIPA: signed,
                                requireTunnel: decision.requireTunnel,
                                device: dependencies.deviceInstall
                            ) { percent, stage in
                                let fraction = Double(percent) / 100
                                onProgress(fraction, stage)
                                if percent > 0 {
                                    dependencies.report(job: .install, progress: fraction,
                                                        subject: decision.displayName, status: stage)
                                }
                            }
                            Self.cleanupStagedCopyIfEnabled(decision.input, dependencies: dependencies)
                            // iOS owns the install from here — publish the handoff so the
                            // mini-player and the pipeline sheet confirm it.
                            dependencies.report(job: nil, progress: 1, status: message)
                            dependencies.pipeline.markHandoffReady(subject: decision.displayName)
                            return message
                        } catch {
                            let detail = error.localizedDescription
                            dependencies.report(job: nil, progress: 1, subject: detail, status: "Failed: \(detail)")
                            throw error
                        }
                    }
                )
            )
            case .credentialHandoff(let request):
                CredentialHandoffView().environmentObject(deps)
            }
        }
        .sheet(isPresented: $presentingPipeline) {
            OneViewPipelineSheet()
                .environmentObject(deps)
        }
        .alert("Could not complete this link",
               isPresented: Binding(get: { workspace.routerError != nil },
                                    set: { if !$0 { workspace.routerError = nil } })) {
            Button("OK", role: .cancel) { workspace.routerError = nil }
        } message: {
            Text(workspace.routerError ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .klyxIPAImported)) { note in
            guard let url = note.object as? URL else { return }
            workspace.evaluate(url, dependencies: deps)
        }
        .onReceive(NotificationCenter.default.publisher(for: .klyxCodeScanned)) { note in
            guard let code = note.object as? String else { return }
            routeScannedCode(code)
        }
        .onReceive(NotificationCenter.default.publisher(for: .klyxTabRequested)) { note in
            guard let raw = note.object as? String,
                  let id = KlyxTabID(rawValue: raw),
                  let tab = KlyxTab(tabID: id) else { return }
            workspace.tab = tab
        }
        .onReceive(NotificationCenter.default.publisher(for: .klyxCredentialHandoffRequested)) { _ in
            workspace.presentCredentialHandoff(dependencies: deps)
        }
        .onAppear {
            if !appliedLaunchTab {
                appliedLaunchTab = true
                if let launch = KlyxTab(tabID: appearance.launchTab) {
                    workspace.tab = launch
                }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                Task { await deps.clipboard.poll() }
            }
        }
    }

    // MARK: - Tab bar

    private var tabBar: some View {
        TabView(selection: $workspace.tab) {
            ForEach(appearance.tabOrder, id: \.self) { id in
                tabScreen(for: id)
                    .tabItem { tabItem(for: id) }
                    .tag(tab(for: id))
            }
        }
    }

    @ViewBuilder
    private func tabScreen(for id: KlyxTabID) -> some View {
        switch id {
        case .discover: DiscoverView()
        case .containers: ContainersView()
        case .sources: SourcesTab()
        case .settings: SettingsTab()
        }
    }

    @ViewBuilder
    private func tabItem(for id: KlyxTabID) -> some View {
        let tab = tab(for: id)
        if appearance.iconOnlyTabBar {
            Image(systemName: tab.systemImage)
                .accessibilityLabel(tab.title)
        } else {
            Label(tab.title, systemImage: tab.systemImage)
        }
    }

    private func tab(for id: KlyxTabID) -> KlyxTab {
        KlyxTab(tabID: id) ?? .discover
    }

    private var preferredScheme: ColorScheme? {
        switch appearance.theme.schemeHint {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    /// Post-install cleanup: when enabled in Settings → IPA & Signing Rules, the
    /// staged copy is deleted once the app has been handed off to iOS. Failures are
    /// non-fatal — the staged file is disk usage, not state.
    private static func cleanupStagedCopyIfEnabled(_ input: ReviewedIPA,
                                                   dependencies: DependencyContainer) {
        guard dependencies.signingRules.rules.deleteStagedAfterInstall else { return }
        let staged = input.url
        // Only ever delete inside the app's own staging areas; never a user file.
        let stagedRoot = KlyxPaths.stagedIPAs.standardizedFileURL.path + "/"
        let workRoot = KlyxPaths.work.standardizedFileURL.path + "/"
        let downloadRoot = KlyxPaths.downloadedIPAs.standardizedFileURL.path
        let candidate = staged.standardizedFileURL.path
        let isContentAddressedDownload = candidate == downloadRoot || candidate.hasPrefix(downloadRoot + "/")
        guard !isContentAddressedDownload,
              candidate.hasPrefix(stagedRoot) || candidate.hasPrefix(workRoot) else { return }
        try? FileManager.default.removeItem(at: staged)
    }

    // MARK: - Code routing (QR / Direct URL)

    private func routeScannedCode(_ raw: String) {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }

        if let url = URL(string: code), url.scheme?.lowercased() == Klyx.urlScheme {
            KlyxDeepLink.handle(url, workspace: workspace, state: AppState.shared, deps: deps)
            return
        }

        let lowered = code.lowercased()
        if lowered.hasPrefix("github:") || lowered.hasSuffix(".json") || lowered.contains("source.json") {
            // Route through the same https://-only policy as the add-source sheet —
            // a raw clipboard string must not reach the network without normalize.
            guard SourceURLPolicy.normalize(code) != nil else {
                workspace.routerError = "That source address isn't allowed (https links and github:owner/repo only)."
                return
            }
            Task {
                do {
                    try await deps.repository.addSource(code)
                    workspace.tab = .sources
                } catch {
                    workspace.routerError = error.localizedDescription
                }
            }
            return
        }
        if lowered.hasPrefix("https://") || lowered.hasPrefix("http://"),
           lowered.hasSuffix(".ipa") || lowered.hasSuffix(".tipa") {
            let encoded = code.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? code
            if let url = URL(string: "klyxsign://install?url=\(encoded)") {
                KlyxDeepLink.handle(url, workspace: workspace, state: AppState.shared, deps: deps)
            }
            return
        }
        workspace.routerError = "That code isn't an app link, install link, or source."
    }
}

extension Notification.Name {
    /// Posted when a file has been copied into the inbox. The shell owns routing, so the
    /// Containers feature only reports that a file arrived.
    static let klyxIPAImported = Notification.Name("KlyxSign.ipaImported")
}
