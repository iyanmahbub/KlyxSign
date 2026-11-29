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
//  Recognized routes:
//    klyxsign://install?url=<https url>&sha256=<digest>  HTTPS-only checked download then inspection
//    klyxsign://import-cert                 generic guided credential import
//    klyxsign://install?path=<file path>    route a local IPA
//    klyxsign://install?url=<https url>&tunnel=1
//                                          confirm a paired install on the normal route sheet
//    klyxsign://tab/<discover|containers|sources|settings>
//    legacy `library` and `certificates` tab links map to Containers and Settings
//    klyxsign://transfer                    start the local uploader
//    klyxsign://source?url=<https url>      subscribe an AltStore-style source
//                                          (the altdirect.app hand-off shape) and
//                                          open Discover
//    anything else                          AppState.handleOpen(url)
//

import Foundation
import KlyxShared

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
        if url.isFileURL && ["ipa", "tipa"].contains(url.pathExtension.lowercased()) {
            // Files / AirDrop: coordinate and stage before yielding to async work,
            // while the incoming security scope is guaranteed to be active.
            do {
                let copy = try deps.containers.stageUniqueIncomingFile(from: url)
                workspace.evaluate(copy, dependencies: deps)
            } catch {
                workspace.routerError = error.localizedDescription
            }
            return
        }
        guard url.scheme?.lowercased() == Klyx.urlScheme else {
            state.handleOpen(url)
            return
        }

        // klyxsign://tab/library  ->  host "tab", path "/library"
        let host = url.host()?.lowercased() ?? ""
        let component = url.pathComponents.filter { $0 != "/" }.first?.lowercased() ?? ""
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        switch host {
        case "tab":
            let destination: KlyxTab?
            switch component {
            case "library": destination = .containers
            case "certificates", "signing": destination = .settings
            default: destination = KlyxTab.allCases.first {
                $0.title.lowercased() == component || String(describing: $0).lowercased() == component
            }
            }
            if let destination {
                workspace.tab = destination
            } else {
                workspace.routerError = "Unknown tab \"\(component)\" in the link."
            }

        case let route where Self.isCredentialImportRouteHost(route):
            workspace.tab = .settings
            workspace.presentCredentialHandoff(dependencies: deps)

        case "install":
            handleInstallQuery(query, workspace: workspace, deps: deps)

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
            handleSourceQuery(query, workspace: workspace, deps: deps)

        default:
            state.handleOpen(url)
        }
    }

    private static func handleInstallQuery(_ query: [URLQueryItem], workspace: KlyxWorkspace, deps: DependencyContainer) {
        func value(_ name: String) -> String? {
            query.first(where: { $0.name == name })?.value
        }

        if let path = value("path") {
            workspace.evaluate(URL(fileURLWithPath: path), dependencies: deps)
            return
        }
        guard let remote = value("url") else {
            // A silent no-op is the worst answer to a broken link: say so instead.
            workspace.routerError = "This install link has no ?url= or ?path= parameter."
            return
        }
        guard let target = httpsInstallLinkTarget(remote), let remoteURL = URL(string: target) else {
            workspace.routerError = "Install links must contain an absolute HTTPS URL without credentials or fragments."
            return
        }
        let wantsTunnel = ["1", "true", "yes"].contains((value("tunnel") ?? "").lowercased())
        let expectedSHA256 = value("sha256")
        if wantsTunnel {
            guard deps.deviceInstall?.isTunnelAvailable == true else {
                workspace.routerError = DeviceInstallError.unavailable.localizedDescription
                return
            }
            guard deps.deviceInstall?.isPaired == true else {
                workspace.routerError = DeviceInstallError.notPaired.localizedDescription
                return
            }
        }
        // A link may request a route. It cannot consent to signing or installing.
        Task {
            await downloadAndRoute(remoteURL,
                                   expectedSHA256: expectedSHA256,
                                   requireTunnel: wantsTunnel,
                                   workspace: workspace,
                                   deps: deps)
        }
    }

    private static func handleSourceQuery(_ query: [URLQueryItem], workspace: KlyxWorkspace, deps: DependencyContainer) {
        let raw = query.first(where: { $0.name == "url" })?.value
        guard let raw, let target = Self.sourceLinkTarget(raw) else {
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
    }

    /// Validates a `?url=` parameter for the source route: absolute http(s) only,
    /// so a crafted link cannot point the catalog loader at a file URL or a
    /// custom scheme. Returns the normalised absolute string, or nil.
    nonisolated static func sourceLinkTarget(_ raw: String) -> String? {
        SourceURLPolicy.normalize(raw)?.absoluteString
    }

    nonisolated static func isCredentialImportRouteHost(_ host: String) -> Bool {
        host.caseInsensitiveCompare("import-cert") == .orderedSame
    }

    /// Install handoffs are stricter than repository links: they must already be an
    /// absolute HTTPS URL, because a deep link must not downgrade the download path.
    nonisolated static func httpsInstallLinkTarget(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.utf8.count <= SourceURLPolicy.maximumURLBytes,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }),
              let url = URL(string: trimmed),
              url.scheme?.lowercased() == "https",
              SourceURLPolicy.isAllowed(url) else { return nil }
        return url.absoluteString
    }

    /// Downloads an IPA through the transport port, then routes it.
    private static func downloadAndRoute(_ url: URL,
                                         expectedSHA256: String?,
                                         requireTunnel: Bool,
                                         workspace: KlyxWorkspace,
                                         deps: DependencyContainer) async {
        deps.report(job: .download, progress: 0, subject: url.lastPathComponent)
        do {
            let local = try await deps.transport.downloadIPA(from: url, expectedSHA256: expectedSHA256)
            deps.report(job: nil, progress: 1, status: "Downloaded")
            workspace.evaluate(local, requireTunnel: requireTunnel, dependencies: deps)
        } catch {
            workspace.routerError = error.localizedDescription
            deps.report(job: nil, progress: 1, status: "Failed")
        }
    }
}
