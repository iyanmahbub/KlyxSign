//
//  RepositoryCatalogStore.swift
//  KlyxSign/Services
//
//  Actor-isolated catalog feed cache, deduplication snapshot builder, and
//  concurrent URLSession fetch coordinator for `RepositoryCatalogService`.
//

import Foundation
import KlyxShared

struct CatalogSourceDescriptor: Sendable {
    var id: UUID
    var url: String
    var name: String
    var lastRefresh: Date?
    var fallbackFeed: RepositoryCatalogService.ParsedRepositoryFeed
}

struct CatalogRefreshOutcomeBatch: Sendable {
    var snapshot: CatalogSnapshot
    var updatedFeeds: [UUID: RepositoryCatalogService.ParsedRepositoryFeed]
    var statuses: [String: CatalogSourceHealthStatus]
    var checkDates: [String: Date]
}

struct SourceRefreshOutcome: Sendable {
    enum ResultKind: Sendable {
        case parsed(RepositoryCatalogService.ParsedRepositoryFeed)
        case degraded(String)
        case unreachable(String)
    }

    let sourceID: UUID
    let result: ResultKind
}

actor RepositoryCatalogStore {
    private let fetcher: RepositoryCatalogService.FeedFetcher
    private var cachedRawFeeds: [String: RepositoryCatalogService.ParsedRepositoryFeed] = [:]
    private var sourceStatuses: [String: CatalogSourceHealthStatus] = [:]
    private var sourceCheckDates: [String: Date] = [:]
    private var cachedSnapshot: CatalogSnapshot?

    init(fetcher: @escaping RepositoryCatalogService.FeedFetcher) {
        self.fetcher = fetcher
    }

    func fetchAndParseSource(
        url: URL,
        sourceID: UUID,
        normalisedURL: String,
        rawInput: String,
        timestamp: Date
    ) async throws -> RepositoryCatalogService.ParsedRepositoryFeed {
        let data: Data
        do {
            data = try await fetcher(url)
        } catch {
            throw CatalogError.rejected(rawInput)
        }

        let parsed: RepositoryCatalogService.ParsedRepositoryFeed
        do {
            parsed = try RepositoryCatalogService.parseFeedData(
                data,
                sourceID: sourceID.uuidString,
                fallbackName: url.host ?? "Source",
                sourceURL: normalisedURL
            )
        } catch {
            throw CatalogError.rejected(rawInput)
        }

        let key = sourceID.uuidString
        cachedRawFeeds[key] = parsed
        sourceStatuses[key] = .healthy(appCount: parsed.apps.count)
        sourceCheckDates[key] = timestamp
        cachedSnapshot = nil
        return parsed
    }

    func removeSource(id: String) {
        cachedRawFeeds.removeValue(forKey: id)
        sourceStatuses.removeValue(forKey: id)
        sourceCheckDates.removeValue(forKey: id)
        cachedSnapshot = nil
    }

    func invalidateSnapshot() {
        cachedSnapshot = nil
    }

    func refresh(
        sources: [CatalogSourceDescriptor],
        disabledIDs: Set<String>,
        timestamp: Date
    ) async -> CatalogRefreshOutcomeBatch {
        let targetSources = sources.filter { !disabledIDs.contains($0.id.uuidString) }
        let fetchFn = fetcher

        let outcomes = await withTaskGroup(of: SourceRefreshOutcome.self) { group in
            for source in targetSources {
                let sourceID = source.id
                let rawURL = source.url
                let currentName = source.name
                group.addTask {
                    guard let url = URL(string: rawURL) else {
                        return SourceRefreshOutcome(
                            sourceID: sourceID,
                            result: .unreachable("Invalid source URL: \(rawURL)")
                        )
                    }
                    let data: Data
                    do {
                        data = try await fetchFn(url)
                    } catch {
                        return SourceRefreshOutcome(
                            sourceID: sourceID,
                            result: .unreachable(error.localizedDescription)
                        )
                    }
                    do {
                        let parsed = try RepositoryCatalogService.parseFeedData(
                            data,
                            sourceID: sourceID.uuidString,
                            fallbackName: currentName.isEmpty ? (url.host ?? "Source") : currentName,
                            sourceURL: rawURL
                        )
                        return SourceRefreshOutcome(sourceID: sourceID, result: .parsed(parsed))
                    } catch {
                        return SourceRefreshOutcome(
                            sourceID: sourceID,
                            result: .degraded(error.localizedDescription)
                        )
                    }
                }
            }

            var collected: [SourceRefreshOutcome] = []
            for await item in group {
                collected.append(item)
            }
            return collected
        }

        var updatedFeeds: [UUID: RepositoryCatalogService.ParsedRepositoryFeed] = [:]
        for outcome in outcomes {
            let key = outcome.sourceID.uuidString
            sourceCheckDates[key] = timestamp
            switch outcome.result {
            case .parsed(let feed):
                cachedRawFeeds[key] = feed
                sourceStatuses[key] = .healthy(appCount: feed.apps.count)
                updatedFeeds[outcome.sourceID] = feed
            case .degraded(let reason):
                sourceStatuses[key] = .degraded(reason: reason)
            case .unreachable(let reason):
                sourceStatuses[key] = .unreachable(reason: reason)
            }
        }

        let snapshot = buildSnapshot(sources: sources, disabledIDs: disabledIDs)
        cachedSnapshot = snapshot
        return CatalogRefreshOutcomeBatch(
            snapshot: snapshot,
            updatedFeeds: updatedFeeds,
            statuses: sourceStatuses,
            checkDates: sourceCheckDates
        )
    }

    func checkForUpdates(
        installed: [RepositoryCatalogService.InstalledRef],
        available: [RepositoryCatalogService.AvailableRef]
    ) -> UpdateReport {
        let result = RepositoryCatalogService.findUpdates(installed: installed, available: available)
        return UpdateReport(checked: result.checked, updates: result.updates)
    }

    private func buildSnapshot(
        sources: [CatalogSourceDescriptor],
        disabledIDs: Set<String>
    ) -> CatalogSnapshot {
        var feeds: [RepositoryCatalogService.ParsedRepositoryFeed] = []
        for source in sources {
            let id = source.id.uuidString
            guard !disabledIDs.contains(id) else { continue }
            if let status = sourceStatuses[id], !status.isHealthy && cachedRawFeeds[id] == nil && source.fallbackFeed.apps.isEmpty {
                continue
            }
            if let rich = cachedRawFeeds[id] {
                feeds.append(rich)
            } else {
                feeds.append(source.fallbackFeed)
            }
        }
        let merged = RepositoryCatalogService.mergeCatalogFeeds(feeds)
        let health = sources.map { source in
            let id = source.id.uuidString
            let status = sourceStatuses[id] ?? .healthy(appCount: source.fallbackFeed.apps.count)
            return CatalogSourceHealth(
                id: id,
                name: source.name,
                url: source.url,
                isEnabled: !disabledIDs.contains(id),
                lastCheckedAt: sourceCheckDates[id] ?? source.lastRefresh,
                status: status
            )
        }
        return CatalogSnapshot(entries: merged, sourceHealth: health)
    }
}
