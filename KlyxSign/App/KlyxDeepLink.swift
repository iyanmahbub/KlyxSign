//
//  KlyxDeepLink.swift
//  KlyxSign
//
//  Handles the klyxsign:// scheme declared in Config/Info.plist.
//
//  Split of responsibility: KlyxSignerUI's `AppState.handleOpen(_:)` already knows how to
//  deal with file URLs, .p12 and .mobileprovision payloads (it is the app's existing
//  entry point). We only add the host-side routes the brief asks for — installing an IPA
//  through the router, and opening a tab — then delegate anything else to AppState.
//
//  Supported:
//    klyxsign://install?url=<https url>     download then route through SmartInstallRouter
//    klyxsign://install?path=<file path>    route a local IPA
//    klyxsign://tab/<containers|discover|library|certificates|settings>
//    klyxsign://transfer                    start the local uploader
//    anything else                          AppState.handleOpen(url)
//

import Foundation

/// Deep-link routing. Lives in `App/` because it is composition: it decides which tab or
/// job a URL maps to. It used to sit in `Shared/`, the one folder the ports are supposed
/// to own, and did its own downloading and file copying — which meant the "Shared"
/// directory quietly depended on `AppState`, `URLSession` and `FileManager`.
///
/// Now: unknown schemes still go to the signer (`state.handleOpen`, its own URL space),
/// and everything that touches the network or the disk goes through a port.
@MainActor
enum KlyxDeepLink {
    static func handle(_ url: URL, workspace: KlyxWorkspace, state: AppState, deps: DependencyContainer) {
        guard url.scheme?.lowercased() == Klyx.urlScheme else {
            state.handleOpen(url)
            return
        }

        // klyxsign://tab/library  ->  host "tab", path "/library"
        let host = url.host()?.lowercased() ?? ""
        let component = url.pathComponents.filter { $0 != "/" }.first?.lowercased() ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        func value(_ name: String) -> String? {
            query.first(where: { $0.name == name })?.value
        }

        switch host {
        case "tab":
            if let tab = KlyxTab.allCases.first(where: { $0.title.lowercased() == component }) {
                workspace.tab = tab
            }

        case "install":
            if let path = value("path") {
                workspace.evaluate(URL(fileURLWithPath: path))
            } else if let remote = value("url"), let remoteURL = URL(string: remote) {
                Task { await downloadAndRoute(remoteURL, workspace: workspace, deps: deps) }
            }

        case "transfer":
            Task {
                do {
                    try await deps.transport.start()
                    workspace.transferURL = deps.transport.endpoint
                } catch {
                    workspace.routerError = error.localizedDescription
                }
            }

        default:
            state.handleOpen(url)
        }
    }

    /// Downloads an IPA through the transport port, then routes it.
    private static func downloadAndRoute(_ url: URL,
                                         workspace: KlyxWorkspace,
                                         deps: DependencyContainer) async {
        do {
            let local = try await deps.transport.downloadIPA(from: url)
            workspace.evaluate(local)
        } catch {
            workspace.routerError = error.localizedDescription
        }
    }
}
