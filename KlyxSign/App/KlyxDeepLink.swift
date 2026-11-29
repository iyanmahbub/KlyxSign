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
//    klyxsign://install?url=<https url>&tunnel=1
//                                          route through SmartInstallRouter, then sign
//                                          and install over the pairing tunnel (the
//                                          no-computer route: KlyxSign pairs with
//                                          itself on iOS 27) when the plan needs
//                                          SpringBoard. Container apps open the normal
//                                          routing sheet instead of being force-installed
//    klyxsign://tab/<containers|discover|library|certificates|settings>
//    klyxsign://transfer                    start the local uploader
//    klyxsign://source?url=<https url>      subscribe an AltStore-style source
//                                          (the altdirect.app hand-off shape) and
//                                          open Discover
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
            } else {
                workspace.routerError = "Unknown tab \"\(component)\" in the link."
            }

        case "install":
            if let path = value("path") {
                workspace.evaluate(URL(fileURLWithPath: path))
            } else if let remote = value("url") {
                guard let remoteURL = URL(string: remote) else {
                    workspace.routerError = "This link's url parameter is not a usable URL: \(remote)"
                    return
                }
                let wantsTunnel = ["1", "true", "yes"].contains((value("tunnel") ?? "").lowercased())
                Task {
                    if wantsTunnel {
                        await installOverTunnel(remoteURL, workspace: workspace, deps: deps)
                    } else {
                        await downloadAndRoute(remoteURL, workspace: workspace, deps: deps)
                    }
                }
            } else {
                // A silent no-op is the worst answer to a broken link: say so instead.
                workspace.routerError = "This install link has no ?url= or ?path= parameter."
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

        case "source":
            guard let raw = value("url"), let target = Self.sourceLinkTarget(raw) else {
                // A silent no-op is the worst answer to a broken link: say so instead.
                workspace.routerError = "This source link has no usable ?url= parameter (http or https)."
                return
            }
            Task {
                do {
                    try await deps.repository.addSource(target)
                    workspace.tab = .discover
                } catch {
                    workspace.routerError = error.localizedDescription
                }
            }

        default:
            state.handleOpen(url)
        }
    }

    /// Validates a `?url=` parameter for the source route: absolute http(s) only,
    /// so a crafted link cannot point the catalog loader at a file URL or a
    /// custom scheme. Returns the normalised absolute string, or nil.
    nonisolated static func sourceLinkTarget(_ raw: String) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespaces)),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host() != nil else {
            return nil
        }
        return url.absoluteString
    }

    /// Downloads, routes, and installs over the pairing tunnel when the router says
    /// the app needs the home screen. Container candidates fall back to the ordinary
    /// routing sheet ("Add to Containers") rather than being force-installed.
    ///
    /// Goes through the port rather than naming `DeviceLink` here: `App/` is composition
    /// and no rule forbids it, but the routing file should not carry engine detail, and a
    /// test needs to be able to stand in for the tunnel. Progress is reported through the
    /// workspace so the routing sheet can show it.
    private static func installOverTunnel(_ url: URL,
                                          workspace: KlyxWorkspace,
                                          deps: DependencyContainer) async {
        deps.report(job: .install, progress: 0, subject: url.lastPathComponent)
        do {
            guard let device = deps.deviceInstall else {
                workspace.routerError = "This build has no pairing tunnel wired."
                deps.report(job: nil, progress: 1, status: "Failed")
                return
            }
            guard device.isPaired else {
                workspace.routerError = "Pair this iPhone first: Settings → Installing → Pair this iPhone."
                deps.report(job: nil, progress: 1, status: "Failed")
                return
            }
            let outcome = try await device.installRemoteIPA(from: url) { percent, stage in
                workspace.installProgress = (percent, stage)
                if percent > 0 {
                    deps.report(job: .install, progress: Double(percent) / 100,
                                subject: url.lastPathComponent, status: stage)
                }
            }
            workspace.installProgress = nil
            switch outcome {
            case .installed(let message):
                deps.report(job: nil, progress: 1, status: message)
            case .runsInContainer(let localIPA, let displayName):
                deps.report(job: nil, progress: 1, status: "\(displayName): runs in KlyxSign")
                workspace.evaluate(localIPA)
            }
        } catch {
            workspace.installProgress = nil
            workspace.routerError = error.localizedDescription
            deps.report(job: nil, progress: 1, status: "Failed")
        }
    }

    /// Downloads an IPA through the transport port, then routes it.
    private static func downloadAndRoute(_ url: URL,
                                         workspace: KlyxWorkspace,
                                         deps: DependencyContainer) async {
        deps.report(job: .download, progress: 0, subject: url.lastPathComponent)
        do {
            let local = try await deps.transport.downloadIPA(from: url)
            deps.report(job: nil, progress: 1, status: "Downloaded")
            workspace.evaluate(local)
        } catch {
            workspace.routerError = error.localizedDescription
            deps.report(job: nil, progress: 1, status: "Failed")
        }
    }
}
