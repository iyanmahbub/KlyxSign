//
//  KlyxRootView.swift
//  KlyxSign
//
//  The five-tab workspace. Tab selection is owned by KlyxWorkspace, not by
//  AppState.tab (4 tabs) or SharedModel.selectedTab (LiveContainer's own tabs),
//  so neither vendored view can fight the host for selection.
//

import SwiftUI

@MainActor
final class KlyxWorkspace: ObservableObject {
    static let shared = KlyxWorkspace()
    @Published var tab: KlyxTab = .containers
    /// Set when a file arrives from the Inbox/AirDrop and needs a routing decision.
    @Published var pendingInstall: URL?
    @Published var installPlan: InstallPlan?
    @Published var routerError: String?
    /// Live text shown in the transfer panel.
    @Published var transferURL: URL?

    private init() {}

    /// Runs SmartInstallRouter on an IPA and surfaces the result as a sheet.
    func evaluate(_ ipa: URL) {
        routerError = nil
        installPlan = nil
        pendingInstall = ipa
        do {
            let plan = try SmartInstallRouter.plan(for: ipa)
            installPlan = plan
            tab = plan.mode == .container ? .containers : .library
        } catch {
            routerError = error.localizedDescription
        }
    }
}

struct KlyxRootView: View {
    @EnvironmentObject private var workspace: KlyxWorkspace

    var body: some View {
        TabView(selection: $workspace.tab) {
            ContainersTab()
                .tabItem { Label(KlyxTab.containers.title, systemImage: KlyxTab.containers.systemImage) }
                .tag(KlyxTab.containers)

            DiscoverTab()
                .tabItem { Label(KlyxTab.discover.title, systemImage: KlyxTab.discover.systemImage) }
                .tag(KlyxTab.discover)

            LibraryTab()
                .tabItem { Label(KlyxTab.library.title, systemImage: KlyxTab.library.systemImage) }
                .tag(KlyxTab.library)

            CertificatesTab()
                .tabItem { Label(KlyxTab.certificates.title, systemImage: KlyxTab.certificates.systemImage) }
                .tag(KlyxTab.certificates)

            SettingsTab()
                .tabItem { Label(KlyxTab.settings.title, systemImage: KlyxTab.settings.systemImage) }
                .tag(KlyxTab.settings)
        }
        .sheet(item: Binding(
            get: { workspace.installPlan.map(InstallPlanBox.init) },
            set: { if $0 == nil { workspace.installPlan = nil; workspace.pendingInstall = nil } }
        )) { box in
            InstallRoutingSheet(plan: box.plan, ipa: workspace.pendingInstall)
        }
        .alert("Could not read that IPA",
               isPresented: Binding(get: { workspace.routerError != nil },
                                    set: { if !$0 { workspace.routerError = nil } })) {
            Button("OK", role: .cancel) { workspace.routerError = nil }
        } message: {
            Text(workspace.routerError ?? "")
        }
    }
}

/// Identifiable wrapper so a non-Identifiable plan can drive `.sheet(item:)`.
struct InstallPlanBox: Identifiable {
    let id = UUID()
    let plan: InstallPlan
    init(_ plan: InstallPlan) { self.plan = plan }
}
