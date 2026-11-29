//
//  KlyxRootView.swift
//  KlyxSign
//
//  The four-tab workspace. Tab selection is owned by KlyxWorkspace, not by
//  AppState.tab (4 tabs) or SharedModel.selectedTab (LiveContainer's own tabs),
//  so neither vendored view can fight the host for selection.
//
//  This file is also the single place the vendored environment is set up. The feature
//  tabs receive `DependencyContainer`; the screens it hands back (ScreenFactory) read
//  AppState / DataManager / LCAppSortManager, which is why those are injected here and
//  nowhere else.
//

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

    func dismissActiveSheet(dependencies: DependencyContainer = .shared) {
        if case let .some(.install(route)) = activeSheet {
            dependencies.containers.discardStagedIPA(route.input.url)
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
                tab = route.mode == .container ? .containers : .discover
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

    var body: some View {
        TabView(selection: $workspace.tab) {
            DiscoverView()
                .tabItem { Label(KlyxTab.discover.title, systemImage: KlyxTab.discover.systemImage) }
                .tag(KlyxTab.discover)

            ContainersView()
                .tabItem { Label(KlyxTab.containers.title, systemImage: KlyxTab.containers.systemImage) }
                .tag(KlyxTab.containers)

            SourcesHubView()
                .tabItem { Label(KlyxTab.sources.title, systemImage: KlyxTab.sources.systemImage) }
                .tag(KlyxTab.sources)

            SettingsTab()
                .tabItem { Label(KlyxTab.settings.title, systemImage: KlyxTab.settings.systemImage) }
                .tag(KlyxTab.settings)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let candidate = deps.clipboard.candidate {
                ClipboardCandidateBanner(
                    candidate: candidate,
                    onReview: { reviewClipboardCandidate(candidate) },
                    onDismiss: { deps.clipboard.dismissCandidate() }
                )
                .padding(.horizontal, 8)
                .padding(.top, 4)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let job = deps.activeJob {
                KlyxJobMiniPlayer(job: job,
                                  subject: deps.jobSubject,
                                  progress: deps.jobProgress,
                                  status: deps.jobStatus)
            }
        }
        .task {
            deps.clipboard.refreshFromClipboard()
        }
        .onChange(of: scenePhase) { phase in
            if phase == .active {
                deps.clipboard.refreshFromClipboard()
            }
        }
        .sheet(item: Binding(
            get: { workspace.activeSheet },
            set: { newValue in
                if newValue == nil { workspace.dismissActiveSheet(dependencies: deps) }
            }
        )) { sheet in
            switch sheet {
            case .install(let decision):
            InstallRoutingSheet(
                plan: decision,
                actions: InstallActions(
                    addToContainers: { input in
                        // Container guests are signed at launch (LCAppModel does it
                        // before handing over); installing is unpack + register.
                        deps.report(job: .install, progress: 0, subject: decision.displayName)
                        do {
                            let guest = try await deps.containers.importGuest(from: input)
                            deps.containers.discardStagedIPA(decision.input.url)
                            deps.report(job: nil, progress: 1, status: "Added to Containers")
                            return "\(guest.displayName) was added. Open it from Containers to test launch."
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                    },
                    signAndInstall: { request, onProgress in
                        deps.report(job: .sign, progress: 0, subject: decision.displayName)
                        let signed: SignedIPAArtifact
                        do {
                            signed = try await deps.signing.sign(request)
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                        deps.report(job: .install, progress: 0, subject: decision.displayName)
                        do {
                            let message = try await deps.springBoardInstall.install(
                                signedIPA: signed,
                                requireTunnel: decision.requireTunnel,
                                device: deps.deviceInstall
                            ) { percent, stage in
                                let fraction = Double(percent) / 100
                                onProgress(fraction, stage)
                                if percent > 0 {
                                    deps.report(job: .install, progress: fraction,
                                                subject: decision.displayName, status: stage)
                                }
                            }
                            deps.containers.discardStagedIPA(decision.input.url)
                            deps.report(job: nil, progress: 1, status: message)
                            return message
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                    }
                )
            )
            case .credentialHandoff(let request):
                CredentialHandoffView().environmentObject(deps)
            }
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
    }

    private func reviewClipboardCandidate(_ candidate: ClipboardCandidate) {
        guard deps.clipboard.takeCandidate() != nil else { return }
        if candidate.url.scheme?.caseInsensitiveCompare(Klyx.urlScheme) == .orderedSame {
            KlyxDeepLink.handle(candidate.url,
                                workspace: workspace,
                                state: AppState.shared,
                                deps: deps)
            return
        }

        Task {
            deps.report(job: .download, progress: 0, subject: candidate.displayName, status: "Preparing download")
            do {
                let localURL = try await deps.transport.downloadIPA(from: candidate.url)
                deps.report(job: nil, progress: 1, status: "Downloaded")
                deps.feedback.impact()
                workspace.evaluate(localURL, dependencies: deps)
            } catch {
                deps.report(job: nil, progress: 1, status: "Download failed")
                workspace.routerError = error.localizedDescription
            }
        }
    }
}

extension Notification.Name {
    /// Posted when a file has been copied into app-owned staging. The shell owns routing,
    /// so a feature reports the copied URL but never performs pre-flight itself.
    static let klyxIPAImported = Notification.Name("KlyxSign.ipaImported")
}

private struct ClipboardCandidateBanner: View {
    let candidate: ClipboardCandidate
    let onReview: () -> Void
    let onDismiss: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            horizontalLayout
            verticalLayout
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(.quaternary, lineWidth: 1))
        .transition(.move(edge: .top).combined(with: .opacity))
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.86), value: candidate.id)
        .accessibilityElement(children: .contain)
    }

    private var horizontalLayout: some View {
        HStack(spacing: 10) {
            Image(systemName: "doc.badge.arrow.down")
                .font(.title3)
                .foregroundStyle(Color.accentColor)
            message
            Spacer(minLength: 4)
            Button("Review", action: onReview)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            Button("Dismiss", action: onDismiss)
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }

    private var verticalLayout: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "doc.badge.arrow.down")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                message
            }
            HStack {
                Spacer(minLength: 0)
                Button("Review link", action: onReview)
                    .buttonStyle(.borderedProminent)
                Button("Dismiss", action: onDismiss)
                    .buttonStyle(.bordered)
            }
        }
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Install link detected")
                .font(.subheadline.weight(.semibold))
            Text(candidate.displayName)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct KlyxJobMiniPlayer: View {
    let job: KlyxJob
    let subject: String
    let progress: Double
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: iconName)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(subject.isEmpty ? job.title : subject)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(status.isEmpty ? job.title : status)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Text("\(Int(max(0, min(1, progress)) * 100))%")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(Int(max(0, min(1, progress)) * 100)) percent")
            }
            if progress > 0 {
                ProgressView(value: max(0, min(1, progress)))
                    .tint(Color.accentColor)
            } else {
                ProgressView()
                    .tint(Color.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial)
        .overlay(alignment: .top) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(subject.isEmpty ? job.title : subject). \(status). \(Int(max(0, min(1, progress)) * 100)) percent.")
    }

    private var iconName: String {
        switch job {
        case .download: return "arrow.down.circle"
        case .sign: return "signature"
        case .install: return "arrow.down.app"
        case .renewal: return "arrow.clockwise.circle"
        case .pairing: return "iphone.and.arrow.forward"
        }
    }
}
