//
//  KlyxSelfUpdateService.swift
//  KlyxSign/Services
//
//  Actor-isolated checker for the project's own stable and beta release feeds.
//  Feed identity and asset URLs are validated before they reach the About UI.
//

import Foundation
import KlyxShared

actor KlyxSelfUpdateService: SelfUpdatePort {

    typealias FeedFetcher = @Sendable (URL) async throws -> Data

    private let fetchFeed: FeedFetcher
    private let now: () -> Date

    init(fetchFeed: @escaping FeedFetcher = Self.liveFeedFetcher,
         now: @escaping () -> Date = { Date() }) {
        self.fetchFeed = fetchFeed
        self.now = now
    }

    func check(channel: KlyxReleaseChannel,
               installedVersion: String) async throws -> KlyxSelfUpdateReport {
        let feedURL = channel.feedURL
        let data = try await fetchFeed(feedURL)
        guard data.count <= 1_048_576 else { throw KlyxSelfUpdateError.feedTooLarge }
        let release = try Self.parseRelease(from: data)
        return KlyxSelfUpdateReport(
            channel: channel,
            installedVersion: installedVersion,
            release: release,
            checkedAt: now()
        )
    }

    nonisolated static func parseRelease(from data: Data) throws -> KlyxReleaseInfo? {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw KlyxSelfUpdateError.invalidFeed("The feed root is not a JSON object.")
        }

        let apps = root["apps"] as? [[String: Any]] ?? []
        let appIdentity = apps.first?["bundleIdentifier"] as? String
            ?? apps.first?["identifier"] as? String
        let feedIdentity = root["identifier"] as? String
            ?? root["bundleIdentifier"] as? String
            ?? appIdentity
        guard feedIdentity == Klyx.bundleID else {
            throw KlyxSelfUpdateError.wrongProduct
        }

        let releaseObject = root["latest"] as? [String: Any]
            ?? (root["versions"] as? [[String: Any]])?.first
            ?? (apps.first?["versions"] as? [[String: Any]])?.first
        guard let releaseObject else { return nil }

        guard let version = releaseObject["version"] as? String,
              !version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KlyxSelfUpdateError.invalidFeed("The latest entry has no version string.")
        }
        let rawDownloadURL = releaseObject["downloadURL"] as? String
            ?? releaseObject["url"] as? String
        guard let rawDownloadURL,
              let downloadURL = officialDownloadURL(rawDownloadURL) else {
            throw KlyxSelfUpdateError.invalidFeed("The release asset is not an HTTPS KlyxSign GitHub release download.")
        }

        let tag = releaseObject["tag"] as? String
        let releaseURL = tag.flatMap { officialReleaseURL(for: $0) } ?? downloadURL
        let rawSHA = releaseObject["sha256"] as? String
        let sha = rawSHA.flatMap { value -> String? in
            let clean = value.lowercased()
            let hexadecimal = CharacterSet(charactersIn: "0123456789abcdef")
            guard clean.count == 64,
                  clean.unicodeScalars.allSatisfy({ hexadecimal.contains($0) }) else { return nil }
            return clean
        }
        let minimumOS = releaseObject["minOS"] as? String
            ?? releaseObject["minOSVersion"] as? String
        let publishedString = releaseObject["published"] as? String
            ?? releaseObject["date"] as? String

        return KlyxReleaseInfo(
            version: version,
            downloadURL: downloadURL,
            releaseURL: releaseURL,
            sha256Hex: sha,
            minimumOS: minimumOS,
            publishedAt: publishedString.flatMap { parseDate($0) }
        )
    }

    nonisolated private static func officialDownloadURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.host?.lowercased() == "github.com",
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.path.lowercased().hasPrefix("/raynmahbub/klyxsign/releases/download/") else {
            return nil
        }
        return url
    }

    nonisolated private static func officialReleaseURL(for tag: String) -> URL? {
        guard !tag.isEmpty, tag.utf8.count <= 120,
              tag.unicodeScalars.allSatisfy({
                  CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-").contains($0)
              }) else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/raynmahbub/KlyxSign/releases/tag/\(tag)"
        return components.url
    }

    nonisolated private static func parseDate(_ value: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: value) { return date }
        return ISO8601DateFormatter().date(from: value)
    }

    nonisolated private static func liveFeedFetcher(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(Klyx.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw KlyxSelfUpdateError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw KlyxSelfUpdateError.invalidFeed("The release feed returned a non-HTTP response.")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw KlyxSelfUpdateError.httpStatus(http.statusCode)
        }
        return data
    }
}
