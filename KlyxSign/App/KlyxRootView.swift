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

@MainActor
final class KlyxWorkspace: ObservableObject {
    static let shared = KlyxWorkspace()
    @Published var tab: KlyxTab = .containers
    /// Set when a file arrives from the Inbox/AirDrop and needs a routing decision.
    @Published var pendingInstall: URL?
    @Published var decision: RouteDecision?
    @Published var routerError: String?
    /// Live text shown in the transfer panel.
    @Published var transferURL: URL?
    /// (percent, stage) while a `klyxsign://install` job runs over the pairing tunnel.
    /// The routing sheet reads this; nothing here knows how the install is performed.
    @Published var installProgress: (percent: Int, stage: String)?

    private init() {}

    /// Runs the router on an IPA and surfaces the result as a sheet.
    func evaluate(_ ipa: URL) {
        routerError = nil
        decision = nil
        pendingInstall = ipa
        do {
            let plan = try SmartInstallRouter.plan(for: ipa)
            decision = RouteDecision(mode: plan.mode == .container ? .container : .springboard,
                                     displayName: plan.displayName,
                                     bundleID: plan.bundleID,
                                     version: plan.version,
                                     hasPush: plan.hasPush,
                                     hasExtensions: plan.hasExtensions,
                                     reasons: plan.reasons)
            tab = plan.mode == .container ? .containers : .library
        } catch {
            routerError = error.localizedDescription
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
        .sheet(item: $workspace.decision) { decision in
            InstallRoutingSheet(
                plan: decision,
                ipa: workspace.pendingInstall,
                installProgress: workspace.installProgress,
                actions: InstallActions(
                    addToContainers: { ipa in
                        // Container guests are signed at launch (LCAppModel does it
                        // before handing over); installing is unpack + register.
                        deps.report(job: .install, progress: 0, subject: decision.displayName)
                        do {
                            let guest = try await deps.containers.importGuest(from: ipa)
                            deps.report(job: nil, progress: 1, status: "Added to Containers")
                            return "\(guest.displayName) now runs inside KlyxSign. Find it in Containers."
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                    },
                    signAndInstall: { ipa, onProgress in
                        deps.report(job: .sign, progress: 0, subject: decision.displayName)
                        let signed: URL
                        do {
                            signed = try await deps.signing.sign(ipa: ipa)
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                        deps.report(job: .install, progress: 0, subject: decision.displayName)
                        do {
                            let message = try await SpringBoardInstallService.shared.install(
                                signedIPA: signed,
                                name: decision.displayName,
                                bundleID: decision.bundleID,
                                version: decision.version
                            ) { percent, stage in
                                workspace.installProgress = (percent, stage)
                                let fraction = Double(percent) / 100
                                onProgress(fraction, stage)
                                if percent > 0 {
                                    deps.report(job: .install, progress: fraction,
                                                subject: decision.displayName, status: stage)
                                }
                            }
                            deps.report(job: nil, progress: 1, status: "Installed")
                            return message
                        } catch {
                            deps.report(job: nil, progress: 1, status: "Failed")
                            throw error
                        }
                    }
                )
            )
        }
        .alert("Could not read that IPA",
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
