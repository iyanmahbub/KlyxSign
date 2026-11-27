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

@MainActor
enum KlyxDeepLink {
    static func handle(_ url: URL, workspace: KlyxWorkspace, state: AppState) {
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
                Task { await downloadAndRoute(remoteURL, workspace: workspace) }
            }

        case "transfer":
            Task { await LocalTransferService.shared.start() }

        default:
            state.handleOpen(url)
        }
    }

    /// Downloads an IPA to the Inbox, then routes it.
    private static func downloadAndRoute(_ url: URL, workspace: KlyxWorkspace) async {
        do {
            let (tmp, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                throw SayoError("The server returned HTTP \(http.statusCode).")
            }
            let name = url.lastPathComponent.isEmpty ? "download.ipa" : url.lastPathComponent
            let dest = KlyxPaths.inbox.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            workspace.evaluate(dest)
        } catch {
            workspace.routerError = error.localizedDescription
        }
    }
}
