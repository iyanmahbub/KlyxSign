//
//  AnisetteSourceService.swift
//  KlyxSign/Services
//
//  Configurable Anisette source adapter (`AnisetteSourcePort`):
//    * persists source selection (Automatic, Community Server, Local AltServer, On-Device)
//    * computes deterministic fallback chains with URL / `host:6969` normalization
//    * parses `/v3/client_info` metadata and aligns GrandSlam `User-Agent` + `X-MMe-Client-Info`
//    * probes `/v3/client_info` with latency measurement and credential-free diagnostics
//    * optionally discovers LAN AltServer instances over `_altserver._tcp`
//

import Foundation
import KlyxShared
import Network

@MainActor
final class AnisetteSourceService: AnisetteSourcePort, ObservableObject {

    typealias ProbeTransport = @Sendable (URL) async throws -> (Data, Int)

    static let storageKey = "klyx.anisette.source.v1"
    static let altServerDefaultPort = 6969
    static let bonjourServiceType = "_altserver._tcp"

    @Published private(set) var currentSource: AnisetteSource
    @Published private(set) var discoveredLocalHosts: [String] = []

    var presets: [AnisettePreset] { AnisettePreset.curated }
    let isOnDeviceSupported: Bool

    private let defaults: UserDefaults
    private let stateProvider: () -> AppState
    private let probeTransport: ProbeTransport
    private var browser: NWBrowser?

    init(defaults: UserDefaults = .standard,
         stateProvider: @escaping () -> AppState = { AppState.shared },
         isOnDeviceSupported: Bool = false,
         probeTransport: ProbeTransport? = nil) {
        self.defaults = defaults
        self.stateProvider = stateProvider
        self.isOnDeviceSupported = isOnDeviceSupported
        self.probeTransport = probeTransport ?? Self.liveProbeTransport
        self.currentSource = Self.loadStoredSource(from: defaults, fallbackURL: stateProvider().settings.anisetteURL)
    }

    deinit {
        browser?.cancel()
    }

    func setSource(_ source: AnisetteSource) {
        currentSource = source
        if let encoded = try? JSONEncoder().encode(source) {
            defaults.set(encoded, forKey: Self.storageKey)
        }
        syncLegacyAnisetteSetting(for: source)
    }

    func fallbackChain(for source: AnisetteSource) -> [AnisetteEndpointCandidate] {
        Self.resolveFallbackChain(
            for: source,
            discoveredLocalHosts: discoveredLocalHosts
        )
    }

    func testSource(_ source: AnisetteSource) async -> AnisetteHealthReport {
        let candidates = fallbackChain(for: source)
        let checkedAt = Date()
        guard !candidates.isEmpty else {
            return AnisetteHealthReport(
                source: source,
                isReachable: false,
                resolvedEndpoint: source.displayName,
                latencyMilliseconds: nil,
                clientInfo: nil,
                detail: "No valid endpoint configured. Enter a valid HTTPS/HTTP URL or host:6969 address.",
                checkedAt: checkedAt
            )
        }

        var diagnostics: [String] = []
        for candidate in candidates {
            let result = await probe(candidate: candidate, source: source, checkedAt: checkedAt)
            if result.isReachable {
                return result
            }
            diagnostics.append("\(candidate.label): \(result.detail)")
        }

        return AnisetteHealthReport(
            source: source,
            isReachable: false,
            resolvedEndpoint: candidates.first?.label ?? source.displayName,
            latencyMilliseconds: nil,
            clientInfo: nil,
            detail: diagnostics.joined(separator: " | "),
            checkedAt: checkedAt
        )
    }

    // MARK: - Optional Bonjour discovery for Local AltServer

    func startLANDiscovery() {
        guard browser == nil else { return }
        let descriptor = NWBrowser.Descriptor.bonjour(type: Self.bonjourServiceType, domain: nil)
        let nwBrowser = NWBrowser(for: descriptor, using: .tcp)
        nwBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let hosts = results.compactMap { result -> String? in
                guard case .service(let name, _, let domain, _) = result.endpoint else { return nil }
                let cleanDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let host = cleanDomain.isEmpty ? "\(name).local" : "\(name).\(cleanDomain)"
                return "\(host):\(Self.altServerDefaultPort)"
            }
            Task { @MainActor [weak self] in
                self?.discoveredLocalHosts = Array(Set(hosts)).sorted()
            }
        }
        nwBrowser.start(queue: DispatchQueue(label: "org.klyx.anisette.bonjour"))
        browser = nwBrowser
    }

    func stopLANDiscovery() {
        browser?.cancel()
        browser = nil
    }

    // MARK: - Private probing & persistence

    private func probe(candidate: AnisetteEndpointCandidate,
                       source: AnisetteSource,
                       checkedAt: Date) async -> AnisetteHealthReport {
        switch candidate {
        case .onDevice:
            if isOnDeviceSupported {
                return AnisetteHealthReport(
                    source: source,
                    isReachable: true,
                    resolvedEndpoint: candidate.label,
                    latencyMilliseconds: 0,
                    clientInfo: AnisetteClientInfo(
                        protocolVersion: "local",
                        clientInfo: AnisetteClientInfo.defaultClientInfo,
                        userAgent: AnisetteClientInfo.defaultUserAgent
                    ),
                    detail: "Local on-device anisette provider is available.",
                    checkedAt: checkedAt
                )
            }
            return AnisetteHealthReport(
                source: source,
                isReachable: false,
                resolvedEndpoint: candidate.label,
                latencyMilliseconds: nil,
                clientInfo: nil,
                detail: "On-device anisette data is not supported on stock iOS builds.",
                checkedAt: checkedAt
            )

        case .communityServer(let baseURL), .localAltServer(let baseURL):
            let endpoint = Self.clientInfoEndpoint(for: baseURL)
            let start = CFAbsoluteTimeGetCurrent()
            do {
                let (data, statusCode) = try await probeTransport(endpoint)
                let elapsedMs = max(1, Int(((CFAbsoluteTimeGetCurrent() - start) * 1000).rounded()))
                guard (200..<300).contains(statusCode) else {
                    return AnisetteHealthReport(
                        source: source,
                        isReachable: false,
                        resolvedEndpoint: baseURL.absoluteString,
                        latencyMilliseconds: elapsedMs,
                        clientInfo: nil,
                        detail: "Server returned HTTP \(statusCode) from /v3/client_info.",
                        checkedAt: checkedAt
                    )
                }
                if let parsed = Self.parseClientInfo(from: data) {
                    let kind = parsed.isMacClient ? "Mac" : "iOS/Custom"
                    return AnisetteHealthReport(
                        source: source,
                        isReachable: true,
                        resolvedEndpoint: baseURL.absoluteString,
                        latencyMilliseconds: elapsedMs,
                        clientInfo: parsed,
                        detail: "Protocol \(parsed.protocolVersion) (\(kind) client metadata aligned).",
                        checkedAt: checkedAt
                    )
                }
                return AnisetteHealthReport(
                    source: source,
                    isReachable: false,
                    resolvedEndpoint: baseURL.absoluteString,
                    latencyMilliseconds: elapsedMs,
                    clientInfo: nil,
                    detail: "Endpoint responded (HTTP \(statusCode)) but /v3/client_info payload was invalid.",
                    checkedAt: checkedAt
                )
            } catch {
                return AnisetteHealthReport(
                    source: source,
                    isReachable: false,
                    resolvedEndpoint: baseURL.absoluteString,
                    latencyMilliseconds: nil,
                    clientInfo: nil,
                    detail: Self.sanitizedTransportError(error),
                    checkedAt: checkedAt
                )
            }
        }
    }

    private func syncLegacyAnisetteSetting(for source: AnisetteSource) {
        let state = stateProvider()
        switch source {
        case .automatic(let communityURL, _):
            if let normalized = Self.normalizeCommunityURL(communityURL) {
                state.settings.anisetteURL = normalized.absoluteString
            }
        case .communityServer(let url):
            if let normalized = Self.normalizeCommunityURL(url) {
                state.settings.anisetteURL = normalized.absoluteString
            }
        case .localAltServer, .onDevice:
            break
        }
    }

    private static func loadStoredSource(from defaults: UserDefaults, fallbackURL: String) -> AnisetteSource {
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(AnisetteSource.self, from: data) {
            return decoded
        }
        let cleaned = fallbackURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialURL = cleaned.isEmpty ? AnisettePreset.defaultURL : cleaned
        return .automatic(communityURL: initialURL, localHost: "")
    }

    nonisolated private static func liveProbeTransport(url: URL) async throws -> (Data, Int) {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "GET"
        request.setValue(AnisetteClientInfo.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, code)
    }

    nonisolated private static func sanitizedTransportError(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut: return "Request timed out."
            case .cannotFindHost, .dnsLookupFailed: return "Host could not be resolved."
            case .cannotConnectToHost: return "Connection refused by host."
            case .notConnectedToInternet: return "Device is offline."
            case .secureConnectionFailed, .serverCertificateUntrusted: return "TLS certificate validation failed."
            default: return "Network error (\(urlError.code.rawValue))."
            }
        }
        return "Endpoint could not be reached."
    }
}
