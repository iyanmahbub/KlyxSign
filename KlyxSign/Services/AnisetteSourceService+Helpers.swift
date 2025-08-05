//
//  AnisetteSourceService+Helpers.swift
//  KlyxSign/Services
//
//  Pure endpoint, metadata, and fallback helpers shared with Apple ID auth.
//

import Foundation
import KlyxShared

extension AnisetteSourceService {
    // MARK: - Pure / nonisolated helpers (shared with AppleID.swift & tests)

    nonisolated static func resolveFallbackChain(
        for source: AnisetteSource,
        discoveredLocalHosts: [String] = []
    ) -> [AnisetteEndpointCandidate] {
        switch source {
        case .automatic(let communityURL, let localHost):
            var chain: [AnisetteEndpointCandidate] = []
            let resolvedCommunity = normalizeCommunityURL(communityURL)
                ?? normalizeCommunityURL(AnisettePreset.defaultURL)
            if let resolvedCommunity {
                chain.append(.communityServer(resolvedCommunity))
            }
            var seenLocal = Set<URL>()
            for rawHost in [localHost] + discoveredLocalHosts {
                if let localURL = normalizeLocalHost(rawHost), seenLocal.insert(localURL).inserted {
                    chain.append(.localAltServer(localURL))
                }
            }
            chain.append(.onDevice)
            return chain

        case .communityServer(let url):
            guard let normalized = normalizeCommunityURL(url) else { return [] }
            return [.communityServer(normalized)]

        case .localAltServer(let host):
            var candidates: [AnisetteEndpointCandidate] = []
            var seen = Set<URL>()
            let rawList = host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? discoveredLocalHosts
                : [host]
            for entry in rawList {
                if let normalized = normalizeLocalHost(entry), seen.insert(normalized).inserted {
                    candidates.append(.localAltServer(normalized))
                }
            }
            return candidates

        case .onDevice:
            return [.onDevice]
        }
    }

    nonisolated static func normalizeCommunityURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let candidate = (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
            ? trimmed
            : "https://\(trimmed)"
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    nonisolated static func normalizeLocalHost(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        let candidate = (lower.hasPrefix("http://") || lower.hasPrefix("https://"))
            ? trimmed
            : "http://\(trimmed)"
        guard var components = URLComponents(string: candidate),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty else {
            return nil
        }
        components.scheme = scheme
        if components.port == nil {
            components.port = altServerDefaultPort
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        return components.url
    }

    nonisolated static func loginFallbackURLs(configuredURLString: String) -> [URL] {
        let configured = normalizeCommunityURL(configuredURLString)
        let candidates = [configured].compactMap { $0 } + AnisettePreset.curated.compactMap {
            normalizeCommunityURL($0.url)
        }
        var seen = Set<URL>()
        return candidates.filter { seen.insert($0).inserted }
    }

    nonisolated static func clientInfoEndpoint(for baseURL: URL) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL.appendingPathComponent("v3/client_info")
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v3/client_info") {
            return components.url ?? baseURL
        }
        if path.hasSuffix("/v3") {
            path += "/client_info"
        } else {
            path += "/v3/client_info"
        }
        components.path = path
        return components.url ?? baseURL.appendingPathComponent("v3/client_info")
    }

    nonisolated static func v3Endpoint(for baseURL: URL) -> URL {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            return baseURL.appendingPathComponent("v3")
        }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        if path.hasSuffix("/v3/client_info") {
            path.removeLast("/client_info".count)
        } else if !path.hasSuffix("/v3") {
            path += "/v3"
        }
        components.path = path
        return components.url ?? baseURL.appendingPathComponent("v3")
    }

    nonisolated static let requiredV3HeaderNames = [
        "X-Apple-I-MD",
        "X-Apple-I-MD-M",
        "X-Apple-I-MD-RINFO",
        "X-Apple-I-MD-LU",
        "X-Apple-I-SRL-NO"
    ]

    nonisolated static func parseV3Headers(
        from data: Data,
        clientInfo: AnisetteClientInfo
    ) -> [String: String]? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var headers: [String: String] = [:]
        for (key, value) in object {
            guard let value = value as? String else { continue }
            let canonical = requiredV3HeaderNames.first {
                $0.caseInsensitiveCompare(key) == .orderedSame
            } ?? key
            headers[canonical] = value
        }
        for name in requiredV3HeaderNames {
            guard let value = headers[name],
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
        }
        // These values are authoritative: use the exact pair reported by the
        // same /v3/client_info response, not a default or a different /v3 copy.
        headers["X-Mme-Client-Info"] = clientInfo.clientInfo
        headers["User-Agent"] = clientInfo.userAgent
        return headers
    }

    nonisolated static func loginUnreachableMessage(failures: [String]) -> String {
        let details = failures.isEmpty ? "No valid Anisette V3 endpoint is configured." : failures.joined(separator: " | ")
        return "Anisette is unreachable: no configured or built-in V3 server returned valid machine data. "
            + "Check Settings → Anisette and try again. \(details)"
    }

    nonisolated static func parseClientInfo(from data: Data) -> AnisetteClientInfo? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let rawClientInfo = (object["client_info"] as? String)
            ?? (object["clientInfo"] as? String)
            ?? (object["X-MMe-Client-Info"] as? String)
            ?? ""
        guard !rawClientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        let rawProtocol = (object["protocol_version"] as? String)
            ?? (object["protocolVersion"] as? String)
            ?? (object["version"] as? String)
            ?? "v3"
        let rawUserAgent = (object["user_agent"] as? String)
            ?? (object["userAgent"] as? String)
            ?? (object["User-Agent"] as? String)
            ?? ""
        let resolvedUA = rawUserAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? derivedUserAgent(for: rawClientInfo)
            : rawUserAgent

        return AnisetteClientInfo(
            protocolVersion: rawProtocol,
            clientInfo: rawClientInfo,
            userAgent: resolvedUA
        )
    }

    nonisolated static func alignedHeaders(from info: AnisetteClientInfo?) -> (clientInfo: String, userAgent: String) {
        guard let info,
              !info.clientInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return (AnisetteClientInfo.defaultClientInfo, AnisetteClientInfo.defaultUserAgent)
        }
        let resolvedUA = info.userAgent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? derivedUserAgent(for: info.clientInfo)
            : info.userAgent
        return (info.clientInfo, resolvedUA)
    }

    nonisolated static func derivedUserAgent(for clientInfo: String) -> String {
        if clientInfo.contains("Mac OS X") || clientInfo.contains("macOS") {
            return AnisetteClientInfo.defaultUserAgent
        }
        if clientInfo.contains("iPhone OS") || clientInfo.contains("iOS") {
            return "akd/1.0 CFNetwork/1410.0.3 Darwin/22.6.0"
        }
        return AnisetteClientInfo.defaultUserAgent
    }
}
