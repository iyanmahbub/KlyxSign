//
//  CatalogPorts.swift
//  KlyxShared
//
//  Catalog and repository contracts: Source summaries, deduplicated catalog models, and repository/update rules.
//  Public declarations retain the source-compatible KlyxShared contract.
//

import Foundation

/// A repository the user has subscribed to.
public struct SourceSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: String

    public init(id: String,
                name: String,
                url: String) {
        self.id = id
        self.name = name
        self.url = url
    }
}

/// A downloadable app offered by a repository.
public struct RepositoryAppSummary: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var bundleID: String
    public var version: String
    public var sourceName: String

    public init(id: String,
                name: String,
                bundleID: String,
                version: String,
                sourceName: String) {
        self.id = id
        self.name = name
        self.bundleID = bundleID
        self.version = version
        self.sourceName = sourceName
    }
}

/// Report returned by an update check.
public struct UpdateReport: Sendable {
    public var checked: Int
    public var updates: [RepositoryAppSummary]

    public var summary: String {
        if checked == 0 { return "No repositories to check." }
        return updates.isEmpty ? "\(checked) apps checked, all current." : "\(updates.count) of \(checked) have updates."
    }

    public init(checked: Int,
                updates: [RepositoryAppSummary]) {
        self.checked = checked
        self.updates = updates
    }
}

/// Category pills supported by the unified Discover catalog.
public enum CatalogCategory: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case all
    case utilities
    case social
    case emulators
    case media
    case developer

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "All"
        case .utilities: return "Utilities"
        case .social: return "Social"
        case .emulators: return "Emulators"
        case .media: return "Media"
        case .developer: return "Developer"
        }
    }

    public var systemImage: String {
        switch self {
        case .all: return "square.grid.2x2"
        case .utilities: return "wrench.and.screwdriver"
        case .social: return "bubble.left.and.bubble.right"
        case .emulators: return "gamecontroller"
        case .media: return "play.rectangle"
        case .developer: return "hammer"
        }
    }
}

/// Per-source feed health isolated so a malformed or unreachable JSON feed never
/// breaks the rest of the Discover catalog.
public enum CatalogSourceHealthStatus: Codable, Equatable, Hashable, Sendable {
    case healthy(appCount: Int)
    case degraded(reason: String)
    case unreachable(reason: String)

    public var isHealthy: Bool {
        if case .healthy = self { return true }
        return false
    }

    public var badgeTitle: String {
        switch self {
        case .healthy(let count): return "\(count) app(s)"
        case .degraded: return "Malformed JSON"
        case .unreachable: return "Unreachable"
        }
    }

    public var diagnostic: String? {
        switch self {
        case .healthy: return nil
        case .degraded(let reason), .unreachable(let reason): return reason
        }
    }
}

/// Health snapshot for one subscribed repository source.
public struct CatalogSourceHealth: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var url: String
    public var isEnabled: Bool
    public var lastCheckedAt: Date?
    public var status: CatalogSourceHealthStatus
    /// True when the network refresh failed but the archived feed is being served:
    /// the UI shows a "Saved Copy" badge instead of an error-only source.
    public var isSavedCopy: Bool

    public init(id: String,
                name: String,
                url: String,
                isEnabled: Bool,
                lastCheckedAt: Date? = nil,
                status: CatalogSourceHealthStatus,
                isSavedCopy: Bool = false) {
        self.id = id
        self.name = name
        self.url = url
        self.isEnabled = isEnabled
        self.lastCheckedAt = lastCheckedAt
        self.status = status
        self.isSavedCopy = isSavedCopy
    }
}

/// A source that publishes byte-identical content for a catalog offering.
public struct CatalogOfferingSource: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

/// One downloadable build offered for a `bundleIdentifier` from one or more source feeds.
public struct CatalogAppOffering: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var sourceID: String
    public var sourceName: String
    public var version: String
    public var releaseDate: String
    public var sizeBytes: Int64
    public var downloadURL: String
    public var sha256: String?
    public var releaseNotes: String
    /// Additional sources that publish the exact same SHA-256 bytes.
    public var alternateSources: [CatalogOfferingSource]

    public var allSources: [CatalogOfferingSource] {
        var seen = Set<String>()
        return ([CatalogOfferingSource(id: sourceID, name: sourceName)] + alternateSources)
            .filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    public var formattedSize: String {
        guard sizeBytes > 0 else { return "Size unknown" }
        return ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }

    public init(id: String,
                sourceID: String,
                sourceName: String,
                version: String,
                releaseDate: String,
                sizeBytes: Int64,
                downloadURL: String,
                sha256: String? = nil,
                releaseNotes: String,
                alternateSources: [CatalogOfferingSource] = []) {
        self.id = id
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.version = version
        self.releaseDate = releaseDate
        self.sizeBytes = sizeBytes
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.releaseNotes = releaseNotes
        self.alternateSources = alternateSources
    }

    private enum CodingKeys: String, CodingKey {
        case id, sourceID, sourceName, version, releaseDate, sizeBytes, downloadURL
        case sha256, releaseNotes, alternateSources
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        sourceID = try values.decode(String.self, forKey: .sourceID)
        sourceName = try values.decode(String.self, forKey: .sourceName)
        version = try values.decode(String.self, forKey: .version)
        releaseDate = try values.decode(String.self, forKey: .releaseDate)
        sizeBytes = try values.decode(Int64.self, forKey: .sizeBytes)
        downloadURL = try values.decode(String.self, forKey: .downloadURL)
        sha256 = try values.decodeIfPresent(String.self, forKey: .sha256)
        releaseNotes = try values.decode(String.self, forKey: .releaseNotes)
        alternateSources = try values.decodeIfPresent([CatalogOfferingSource].self, forKey: .alternateSources) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        try values.encode(sourceID, forKey: .sourceID)
        try values.encode(sourceName, forKey: .sourceName)
        try values.encode(version, forKey: .version)
        try values.encode(releaseDate, forKey: .releaseDate)
        try values.encode(sizeBytes, forKey: .sizeBytes)
        try values.encode(downloadURL, forKey: .downloadURL)
        try values.encodeIfPresent(sha256, forKey: .sha256)
        try values.encode(releaseNotes, forKey: .releaseNotes)
        try values.encode(alternateSources, forKey: .alternateSources)
    }
}

/// Unified app entry collapsed across all enabled AltStore / ESign / Feather JSON feeds
/// by `bundleIdentifier`, ranked with the highest semantic version as `defaultOffering`.
public struct CatalogAppEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var bundleIdentifier: String
    public var name: String
    public var developerName: String
    public var subtitle: String
    public var localizedDescription: String
    public var iconURL: String?
    public var tintColorHex: String?
    public var screenshotURLs: [String]
    public var category: CatalogCategory
    /// Sorted from highest semantic version to lowest; ties break deterministically.
    public var offerings: [CatalogAppOffering]

    public var id: String { bundleIdentifier.lowercased() }

    /// Highest semantic version offering across all enabled feeds.
    public var defaultOffering: CatalogAppOffering? { offerings.first }

    /// Number of distinct feeds offering this bundle identifier. Source names can
    /// repeat across independent repositories, so this count is keyed by source ID.
    public var sourceCount: Int {
        Set(offerings.flatMap { $0.allSources.map(\.id) }).count
    }

    /// Distinct source names offering this bundle identifier, preserving rank order.
    public var sourceNames: [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for offering in offerings {
            for source in offering.allSources where seen.insert(source.id).inserted {
                ordered.append(source.name)
            }
        }
        return ordered
    }

    public func matches(category filterCategory: CatalogCategory, searchQuery: String) -> Bool {
        if filterCategory != .all && category != filterCategory {
            return false
        }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return name.localizedCaseInsensitiveContains(trimmed)
            || developerName.localizedCaseInsensitiveContains(trimmed)
            || bundleIdentifier.localizedCaseInsensitiveContains(trimmed)
    }

    public init(bundleIdentifier: String,
                name: String,
                developerName: String,
                subtitle: String,
                localizedDescription: String,
                iconURL: String? = nil,
                tintColorHex: String? = nil,
                screenshotURLs: [String],
                category: CatalogCategory,
                offerings: [CatalogAppOffering]) {
        self.bundleIdentifier = bundleIdentifier
        self.name = name
        self.developerName = developerName
        self.subtitle = subtitle
        self.localizedDescription = localizedDescription
        self.iconURL = iconURL
        self.tintColorHex = tintColorHex
        self.screenshotURLs = screenshotURLs
        self.category = category
        self.offerings = offerings
    }
}

/// Snapshot of the deduplicated catalog alongside per-source health badges.
public struct CatalogSnapshot: Equatable, Hashable, Sendable {
    public var entries: [CatalogAppEntry]
    public var sourceHealth: [CatalogSourceHealth]

    public var unhealthySourceCount: Int {
        sourceHealth.filter { $0.isEnabled && !$0.status.isHealthy }.count
    }

    public init(entries: [CatalogAppEntry],
                sourceHealth: [CatalogSourceHealth]) {
        self.entries = entries
        self.sourceHealth = sourceHealth
    }
}

/// Repository catalogue. Implemented by `RepositoryCatalogService`.
public protocol RepositoryCatalogPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func sources() -> [SourceSummary]
    func sourceHealth() -> [CatalogSourceHealth]
    func setSourceEnabled(_ enabled: Bool, id: String)
    func addSource(_ raw: String) async throws
    func removeSource(_ id: String)
    func refreshCatalog() async -> CatalogSnapshot
    func catalogSnapshot() -> CatalogSnapshot
    func apps(from src: SourceSummary) async throws -> [RepositoryAppSummary]
    func checkForUpdates() async -> UpdateReport
}

/// Per-app update/pin rules for repository sources. Implemented by `SourceRulesService`.
/// Skipped apps are hidden from update suggestions; pinned apps sort first in the catalog.
@MainActor
public protocol SourceRulesPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func skippedBundleIDs() -> Set<String>
    func pinnedBundleIDs() -> Set<String>
    func setSkipped(_ skipped: Bool, bundleID: String)
    func setPinned(_ pinned: Bool, bundleID: String)
    func resetAll()
}
