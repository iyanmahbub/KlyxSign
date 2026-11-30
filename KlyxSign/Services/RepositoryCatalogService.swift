//
//  RepositoryCatalogService.swift
//  KlyxSign
//
//  `RepositoryCatalogPort` over KlyxSign's repository model with multi-source
//  AltStore / ESign / Feather JSON feed parsing, per-source fault isolation,
//  category inference, and `bundleIdentifier`-based deduplication.
//
//  Mutable feed caches, deduplication state, and concurrent network fetches live
//  inside `actor RepositoryCatalogStore` so `@MainActor` handles UI snapshots only.
//

import Foundation
import KlyxShared

@MainActor
final class RepositoryCatalogService: RepositoryCatalogPort, ObservableObject {

    typealias FeedFetcher = @Sendable (URL) async throws -> Data

    static let disabledSourcesKey = "klyx.catalog.disabledSources.v1"

    var onChange: (() -> Void)?

    private let stateProvider: () -> AppState
    private let defaults: UserDefaults
    private let store: RepositoryCatalogStore
    private let now: () -> Date

    private var cachedRawFeeds: [String: ParsedRepositoryFeed] = [:]
    private var sourceStatuses: [String: CatalogSourceHealthStatus] = [:]
    private var sourceCheckDates: [String: Date] = [:]
    private var cachedSnapshot: CatalogSnapshot?

    init(stateProvider: @escaping () -> AppState = { AppState.shared },
         defaults: UserDefaults = .standard,
         fetcher: @escaping FeedFetcher = RepositoryCatalogService.defaultFetch,
         now: @escaping () -> Date = { Date() }) {
        self.stateProvider = stateProvider
        self.defaults = defaults
        self.store = RepositoryCatalogStore(fetcher: fetcher)
        self.now = now
    }

    nonisolated private static func defaultFetch(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue(Klyx.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw CatalogFeedFailure.httpStatus(http.statusCode)
        }
        return data
    }

    // MARK: - Sources & Per-Source Health

    func sources() -> [SourceSummary] {
        stateProvider().sources.map {
            SourceSummary(id: $0.id.uuidString, name: $0.name, url: $0.url)
        }
    }

    func sourceHealth() -> [CatalogSourceHealth] {
        let disabled = disabledSourceIDs()
        return stateProvider().sources.map { repo in
            let id = repo.id.uuidString
            let status = sourceStatuses[id] ?? .healthy(appCount: repo.apps.count)
            // Serving the archived feed after a failed refresh is a "Saved Copy":
            // the UI badges it so a user never mistakes a stale list for live data.
            let savedCopy = !status.isHealthy && !repo.apps.isEmpty
            return CatalogSourceHealth(
                id: id,
                name: repo.name,
                url: repo.url,
                isEnabled: !disabled.contains(id),
                lastCheckedAt: sourceCheckDates[id] ?? repo.lastRefresh,
                status: status,
                isSavedCopy: savedCopy
            )
        }
    }

    func setSourceEnabled(_ enabled: Bool, id: String) {
        var disabled = disabledSourceIDs()
        if enabled {
            disabled.remove(id)
        } else {
            disabled.insert(id)
        }
        defaults.set(Array(disabled).sorted(), forKey: Self.disabledSourcesKey)
        cachedSnapshot = nil
        Task { await store.invalidateSnapshot() }
        notifyChange()
    }

    func addSource(_ raw: String) async throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CatalogError.emptySource }

        guard let url = SourceURLPolicy.normalize(trimmed) else {
            throw CatalogError.badURL(trimmed)
        }
        let normalised = url.absoluteString

        let state = stateProvider()
        if state.sources.contains(where: { $0.url.caseInsensitiveCompare(normalised) == .orderedSame }) {
            return
        }

        let sourceID = UUID()
        let timestamp = now()
        let parsed = try await store.fetchAndParseSource(
            url: url,
            sourceID: sourceID,
            normalisedURL: normalised,
            rawInput: trimmed,
            timestamp: timestamp
        )

        let repoApps = Self.convertToRepoApps(parsed, sourceUUID: sourceID)
        let repo = RepoSource(
            id: sourceID,
            url: normalised,
            name: parsed.sourceName,
            iconURL: parsed.iconURL,
            lastRefresh: timestamp,
            apps: repoApps
        )
        state.sources.append(repo)
        state.save()

        cachedRawFeeds[sourceID.uuidString] = parsed
        sourceStatuses[sourceID.uuidString] = .healthy(appCount: parsed.apps.count)
        sourceCheckDates[sourceID.uuidString] = timestamp
        cachedSnapshot = nil
        notifyChange()
    }

    func removeSource(_ id: String) {
        let state = stateProvider()
        guard let index = state.sources.firstIndex(where: { $0.id.uuidString == id }) else { return }
        state.sources.remove(at: index)
        state.save()
        cachedRawFeeds.removeValue(forKey: id)
        sourceStatuses.removeValue(forKey: id)
        sourceCheckDates.removeValue(forKey: id)
        var disabled = disabledSourceIDs()
        if disabled.remove(id) != nil {
            defaults.set(Array(disabled).sorted(), forKey: Self.disabledSourcesKey)
        }
        cachedSnapshot = nil
        Task { await store.removeSource(id: id) }
        notifyChange()
    }

    // MARK: - Multi-Source Refresh & Fault Isolation

    func refreshCatalog() async -> CatalogSnapshot {
        let state = stateProvider()
        let disabled = disabledSourceIDs()
        let descriptors = state.sources.map { repo in
            CatalogSourceDescriptor(
                id: repo.id,
                url: repo.url,
                name: repo.name,
                lastRefresh: repo.lastRefresh,
                fallbackFeed: Self.feedFromStoredRepoSource(repo)
            )
        }

        let timestamp = now()
        let batch = await store.refresh(
            sources: descriptors,
            disabledIDs: disabled,
            timestamp: timestamp
        )

        applyRefreshBatch(batch, timestamp: timestamp, state: state)
        notifyChange()
        return batch.snapshot
    }

    private func applyRefreshBatch(_ batch: CatalogRefreshOutcomeBatch,
                                   timestamp: Date,
                                   state: AppState) {
        sourceStatuses = batch.statuses
        sourceCheckDates = batch.checkDates
        var didMutateState = false

        for (sourceID, feed) in batch.updatedFeeds {
            cachedRawFeeds[sourceID.uuidString] = feed
            if let idx = state.sources.firstIndex(where: { $0.id == sourceID }) {
                state.sources[idx].name = feed.sourceName
                if let icon = feed.iconURL, !icon.isEmpty {
                    state.sources[idx].iconURL = icon
                }
                state.sources[idx].lastRefresh = timestamp
                state.sources[idx].apps = Self.convertToRepoApps(feed, sourceUUID: sourceID)
                didMutateState = true
            }
        }
        if didMutateState {
            state.save()
        }
        cachedSnapshot = batch.snapshot
    }

    func catalogSnapshot() -> CatalogSnapshot {
        if let cachedSnapshot { return cachedSnapshot }
        let feeds = catalogFeeds()
        let merged = Self.mergeCatalogFeeds(feeds)
        let snapshot = CatalogSnapshot(entries: merged, sourceHealth: sourceHealth())
        cachedSnapshot = snapshot
        return snapshot
    }

    private func catalogFeeds() -> [ParsedRepositoryFeed] {
        let state = stateProvider()
        let disabled = disabledSourceIDs()
        var feeds: [ParsedRepositoryFeed] = []
        for repo in state.sources {
            let id = repo.id.uuidString
            guard !disabled.contains(id) else { continue }
            if let status = sourceStatuses[id], !status.isHealthy && cachedRawFeeds[id] == nil && repo.apps.isEmpty {
                continue
            }
            if let rich = cachedRawFeeds[id] {
                feeds.append(rich)
            } else {
                feeds.append(Self.feedFromStoredRepoSource(repo))
            }
        }
        return feeds
    }

    func apps(from source: SourceSummary) async throws -> [RepositoryAppSummary] {
        let state = stateProvider()
        guard let repo = state.sources.first(where: { $0.id.uuidString == source.id }) else {
            throw CatalogError.unknownSource(source.name)
        }
        return repo.apps.map {
            RepositoryAppSummary(
                id: $0.id,
                name: $0.name,
                bundleID: $0.bundleID,
                version: $0.version,
                sourceName: repo.name
            )
        }
    }

    func checkForUpdates() async -> UpdateReport {
        let state = stateProvider()
        let installed = state.library.map {
            InstalledRef(bundleID: $0.bundleID, version: $0.version, sourceName: $0.source)
        }
        let available = state.sources.flatMap { repo in
            repo.apps.map {
                AvailableRef(
                    id: $0.id,
                    name: $0.name,
                    bundleID: $0.bundleID,
                    version: $0.version,
                    sourceName: repo.name
                )
            }
        }
        return await store.checkForUpdates(installed: installed, available: available)
    }

    private func disabledSourceIDs() -> Set<String> {
        Set(defaults.stringArray(forKey: Self.disabledSourcesKey) ?? [])
    }

    private func notifyChange() {
        objectWillChange.send()
        onChange?()
    }
}

// MARK: - Legacy Update & URL Helpers

extension RepositoryCatalogService {

    nonisolated static func findUpdates(installed: [InstalledRef],
                                        available: [AvailableRef]) -> (checked: Int, updates: [RepositoryAppSummary]) {
        var checked = 0
        var updates: [RepositoryAppSummary] = []

        for app in installed {
            var newest: AvailableRef?
            for candidate in available where candidate.bundleID == app.bundleID
                && candidate.sourceName == app.sourceName {
                checked += 1
                if let best = newest {
                    if isNewer(candidate.version, than: best.version) { newest = candidate }
                } else {
                    newest = candidate
                }
            }
            guard let best = newest, isNewer(best.version, than: app.version) else { continue }
            updates.append(RepositoryAppSummary(
                id: best.id,
                name: best.name,
                bundleID: best.bundleID,
                version: best.version,
                sourceName: best.sourceName
            ))
        }
        return (checked, updates)
    }

    nonisolated static func normaliseSourceURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.\\-]*://", options: .regularExpression) != nil
        return hasScheme ? trimmed : "https://" + trimmed
    }

    nonisolated static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let candidateParts = numericComponents(candidate),
              let installedParts = numericComponents(installed) else {
            return candidate != installed
        }
        for index in 0..<max(candidateParts.count, installedParts.count) {
            let left = index < candidateParts.count ? candidateParts[index] : 0
            let right = index < installedParts.count ? installedParts[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    nonisolated static func numericComponents(_ version: String) -> [Int]? {
        var text = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "v" || text.first == "V" { text.removeFirst() }
        guard !text.isEmpty else { return nil }

        var components: [Int] = []
        for part in text.split(separator: ".", omittingEmptySubsequences: false) {
            guard !part.isEmpty, part.allSatisfy(\.isNumber),
                  let value = Int(part) else { return nil }
            components.append(value)
        }
        return components.isEmpty ? nil : components
    }

    private static func feedFromStoredRepoSource(_ repo: RepoSource) -> ParsedRepositoryFeed {
        let sourceID = repo.id.uuidString
        let apps = repo.apps.compactMap { app -> ParsedRepositoryApp? in
            guard !app.bundleID.isEmpty, !app.downloadURL.isEmpty else { return nil }
            let offering = CatalogAppOffering(
                id: app.id,
                sourceID: sourceID,
                sourceName: repo.name,
                version: app.version.isEmpty ? "0" : app.version,
                releaseDate: app.date,
                sizeBytes: app.size,
                downloadURL: app.downloadURL,
                sha256: CatalogChecksum.normalizedSHA256(app.sha256),
                releaseNotes: ""
            )
            return ParsedRepositoryApp(
                bundleIdentifier: app.bundleID,
                name: app.name.isEmpty ? app.bundleID : app.name,
                developerName: app.developer,
                subtitle: app.subtitle,
                localizedDescription: app.description,
                iconURL: app.iconURL.isEmpty ? nil : app.iconURL,
                tintColorHex: app.tint,
                screenshotURLs: app.screenshots,
                explicitCategory: nil,
                offerings: [offering]
            )
        }
        return ParsedRepositoryFeed(
            sourceID: sourceID,
            sourceName: repo.name,
            sourceURL: repo.url,
            iconURL: repo.iconURL,
            apps: apps
        )
    }

    private static func convertToRepoApps(_ feed: ParsedRepositoryFeed, sourceUUID: UUID) -> [RepoApp] {
        feed.apps.compactMap { app in
            guard let top = app.offerings.sorted(by: compareOfferingsDescending).first else {
                return nil
            }
            return RepoApp(
                sourceID: sourceUUID,
                name: app.name,
                bundleID: app.bundleIdentifier,
                developer: app.developerName,
                subtitle: app.subtitle,
                description: app.localizedDescription,
                iconURL: app.iconURL ?? "",
                version: top.version,
                date: top.releaseDate,
                downloadURL: top.downloadURL,
                sha256: top.sha256,
                size: top.sizeBytes,
                tint: app.tintColorHex,
                screenshots: app.screenshotURLs
            )
        }
    }
}

enum CatalogError: LocalizedError {
    case emptySource
    case badURL(String)
    case rejected(String)
    case unknownSource(String)

    var errorDescription: String? {
        switch self {
        case .emptySource:
            return "Enter a repository URL first."
        case .badURL(let raw):
            return "\"\(raw)\" is not an http(s) URL."
        case .rejected(let raw):
            return "That repository could not be read from \(raw). Check the URL and that it returns repo JSON."
        case .unknownSource(let name):
            return "The source \"\(name)\" is no longer in the list."
        }
    }
}
