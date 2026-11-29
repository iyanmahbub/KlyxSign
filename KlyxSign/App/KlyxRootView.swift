//
//  KlyxRootView.swift
//  KlyxSign
//
//  The five-tab workspace. Tab selection is owned by KlyxWorkspace, not by
//  AppState.tab (4 tabs) or SharedModel.selectedTab (LiveContainer's own tabs),
//  so neither vendored view can fight the host for selection.
//
//  This file is also the single place the vendored environment is set up. The feature
//  tabs receive `DependencyContainer`; the screens it hands back (ScreenFactory) read
//  AppState / DataManager / LCAppSortManager, which is why those are injected here and
//  nowhere else.
//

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
    @Published var tab: KlyxTab = .containers
    /// Set when a file arrives from the Inbox/AirDrop and needs a routing decision.
    @Published var decision: RouteDecision?
    @Published var routerError: String?
    @Published private(set) var activeSheet: WorkspaceSheet?
    /// Live text shown in the transfer panel.
    @Published var transferURL: URL?
    private var inspecting = false
    private init() {}

    func presentCredentialHandoff() {
        guard !inspecting else {
            routerError = "Finish reviewing the current IPA before opening a credential handoff."
            return
        }
        if case .some(.install(_)) = activeSheet { decision = nil }
        activeSheet = .credentialHandoff(CredentialHandoffRoute())
    }

    func dismissActiveSheet() {
        if case .some(.install(_)) = activeSheet { decision = nil }
        activeSheet = nil
    }

    /// Runs the router on an IPA and surfaces the result as a sheet.
    func evaluate(_ ipa: URL, requireTunnel: Bool = false) {
        guard !inspecting, decision == nil, activeSheet == nil else {
            routerError = "Finish the current review or credential handoff before opening another item."
            return
        }
        inspecting = true
        Task {
            defer { inspecting = false }
            routerError = nil
            do {
                let (plan, input) = try await Task.detached(priority: .userInitiated) {
                    try SmartInstallRouter.plan(for: ipa)
                }.value
                let preflight = try? await DependencyContainer.shared.ipaPreflight.audit(ipa: input)
                let route = RouteDecision(mode: plan.mode == .container ? .container : .springboard,
                                          input: input,
                                          requireTunnel: requireTunnel,
                                          displayName: plan.displayName,
                                          bundleID: plan.bundleID,
                                          version: plan.version,
                                          hasPush: plan.hasPush,
                                          hasExtensions: plan.hasExtensions,
                                          reasons: plan.reasons,
                                          preflight: preflight)
                decision = route
                activeSheet = .install(route)
                tab = plan.mode == .container ? .containers : .library
            } catch {
                routerError = error.localizedDescription
            }
        }
    }
}

struct KlyxRootView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace

    var body: some View {
        TabView(selection: $workspace.tab) {
            ContainersView()
                .tabItem { Label(KlyxTab.containers.title, systemImage: KlyxTab.containers.systemImage) }
                .tag(KlyxTab.containers)

            DiscoverView()
                .tabItem { Label(KlyxTab.discover.title, systemImage: KlyxTab.discover.systemImage) }
                .tag(KlyxTab.discover)

            SignedLibraryView()
                .tabItem { Label(KlyxTab.library.title, systemImage: KlyxTab.library.systemImage) }
                .tag(KlyxTab.library)

            EngineCertificatesView()
                .tabItem { Label(KlyxTab.certificates.title, systemImage: KlyxTab.certificates.systemImage) }
                .tag(KlyxTab.certificates)

            SettingsTab()
                .tabItem { Label(KlyxTab.settings.title, systemImage: KlyxTab.settings.systemImage) }
                .tag(KlyxTab.settings)
        }
        .sheet(item: Binding(
            get: { workspace.activeSheet },
            set: { newValue in
                if newValue == nil { workspace.dismissActiveSheet() }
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
                            let message = try await SpringBoardInstallService.shared.install(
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
            workspace.evaluate(url)
        }
    }
}

extension Notification.Name {
    /// Posted when a file has been copied into the inbox. The shell owns routing, so the
    /// Containers feature only reports that a file arrived.
    static let klyxIPAImported = Notification.Name("KlyxSign.ipaImported")
}
