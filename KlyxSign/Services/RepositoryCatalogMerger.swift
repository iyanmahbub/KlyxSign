//
//  RepositoryCatalogMerger.swift
//  KlyxSign/Services
//
//  Pure AltStore / SideStore / Feather / ESign JSON feed parser, `bundleIdentifier`
//  deduplication, semantic version ranking, and category inference for
//  `RepositoryCatalogService`.
//

import Foundation
import KlyxShared

enum CatalogFeedFailure: LocalizedError {
    case httpStatus(Int)
    case malformedJSON(String)

    var errorDescription: String? {
        switch self {
        case .httpStatus(let code):
            return "HTTP \(code)"
        case .malformedJSON(let detail):
            return detail
        }
    }
}

enum CatalogChecksum {
    static func normalizedSHA256(_ raw: String?) -> String? {
        guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !value.isEmpty else {
            return nil
        }
        if value.hasPrefix("sha256:") { value.removeFirst("sha256:".count) }
        guard value.utf8.count == 64,
              value.utf8.allSatisfy({
                  ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66)
              }) else { return nil }
        return value
    }
}

extension RepositoryCatalogService {

    struct ParsedRepositoryApp: Equatable, Sendable {
        var bundleIdentifier: String
        var name: String
        var developerName: String
        var subtitle: String
        var localizedDescription: String
        var iconURL: String?
        var tintColorHex: String?
        var screenshotURLs: [String]
        var explicitCategory: String?
        var offerings: [CatalogAppOffering]
    }

    struct ParsedRepositoryFeed: Equatable, Sendable {
        var sourceID: String
        var sourceName: String
        var sourceURL: String
        var iconURL: String?
        var apps: [ParsedRepositoryApp]
    }

    struct InstalledRef: Sendable {
        var bundleID: String
        var version: String
        var sourceName: String
    }

    struct AvailableRef: Sendable {
        var id: String
        var name: String
        var bundleID: String
        var version: String
        var sourceName: String
    }

    /// Parses AltStore / SideStore / Feather / ESign JSON repository feeds into normalized
    /// app entries preserving every version offering and optional SHA-256 checksum.
    nonisolated static func parseFeedData(_ data: Data,
                                          sourceID: String,
                                          fallbackName: String,
                                          sourceURL: String = "") throws -> ParsedRepositoryFeed {
        let jsonObject: Any
        do {
            jsonObject = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        } catch {
            throw CatalogFeedFailure.malformedJSON("Feed is not valid JSON.")
        }

        var root: [String: Any] = [:]
        var appsRaw: [[String: Any]] = []
        if let dict = jsonObject as? [String: Any] {
            root = dict
            appsRaw = try extractAppsArray(from: dict)
        } else if let array = jsonObject as? [[String: Any]] {
            appsRaw = array
        } else {
            throw CatalogFeedFailure.malformedJSON("Top-level JSON value must be an object or array.")
        }

        let meta = root["META"] as? [String: Any] ?? [:]
        let directName = stringValue(in: root, keys: ["name", "Name", "repoName"])
        let metaName = stringValue(in: meta, keys: ["repoName", "name"])
        let resolvedSourceName = !directName.isEmpty
            ? directName
            : (!metaName.isEmpty ? metaName : (fallbackName.isEmpty ? "Source" : fallbackName))
        let rootIcon = nonEmpty(stringValue(in: root, keys: ["iconURL", "icon", "repoIcon"]))

        let parsedApps = appsRaw.compactMap { rawApp in
            parseSingleApp(rawApp, sourceID: sourceID, sourceName: resolvedSourceName)
        }
        return ParsedRepositoryFeed(
            sourceID: sourceID,
            sourceName: resolvedSourceName,
            sourceURL: sourceURL,
            iconURL: rootIcon,
            apps: parsedApps
        )
    }

    nonisolated private static func extractAppsArray(from dict: [String: Any]) throws -> [[String: Any]] {
        for key in ["apps", "Apps", "packages", "data"] {
            if let apps = dict[key] as? [[String: Any]] {
                return apps
            }
        }
        var combined: [[String: Any]] = []
        var foundArray = false
        for (key, val) in dict where key != "META" && key != "news" && key != "userInfo" {
            if let arr = val as? [[String: Any]] {
                combined.append(contentsOf: arr)
                foundArray = true
            }
        }
        if !foundArray && dict["name"] == nil && dict["Name"] == nil && dict["META"] == nil {
            throw CatalogFeedFailure.malformedJSON("JSON object contains no recognizable apps array.")
        }
        return combined
    }

    nonisolated private static func parseSingleApp(_ raw: [String: Any],
                                                   sourceID: String,
                                                   sourceName: String) -> ParsedRepositoryApp? {
        let bundleID = stringValue(in: raw, keys: ["bundleIdentifier", "bundleID", "bundleId", "pkg", "id"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !bundleID.isEmpty else { return nil }

        let appName = stringValue(in: raw, keys: ["name", "Name", "title"])
        let resolvedName = appName.isEmpty ? bundleID : appName
        let developer = stringValue(in: raw, keys: ["developerName", "developer", "dev", "author"])
        let subtitle = stringValue(in: raw, keys: ["subtitle", "shortDescription"])
        let topDesc = stringValue(in: raw, keys: ["localizedDescription", "description", "versionDescription", "desc"])
        let iconURL = nonEmpty(stringValue(in: raw, keys: ["iconURL", "icon", "iconUrl", "image"]))
        let tint = nonEmpty(stringValue(in: raw, keys: ["tintColor", "tint"]))
        let categoryRaw = nonEmpty(stringValue(in: raw, keys: ["category", "genre", "type", "section"]))
        let screenshots = extractScreenshots(from: raw)
        let offerings = parseOfferings(from: raw, bundleID: bundleID, sourceID: sourceID, sourceName: sourceName)
        guard !offerings.isEmpty else { return nil }

        let resolvedDesc = !topDesc.isEmpty
            ? topDesc
            : (offerings.first?.releaseNotes ?? subtitle)

        return ParsedRepositoryApp(
            bundleIdentifier: bundleID,
            name: resolvedName,
            developerName: developer,
            subtitle: subtitle,
            localizedDescription: resolvedDesc,
            iconURL: iconURL,
            tintColorHex: tint,
            screenshotURLs: screenshots,
            explicitCategory: categoryRaw,
            offerings: offerings
        )
    }

    nonisolated private static func parseOfferings(from raw: [String: Any],
                                                   bundleID: String,
                                                   sourceID: String,
                                                   sourceName: String) -> [CatalogAppOffering] {
        var offerings: [CatalogAppOffering] = []
        if let versionsArray = raw["versions"] as? [[String: Any]], !versionsArray.isEmpty {
            for entry in versionsArray {
                let dl = stringValue(in: entry, keys: ["downloadURL", "down", "url", "download", "link"])
                let fallbackDL = dl.isEmpty
                    ? stringValue(in: raw, keys: ["downloadURL", "down", "download", "url", "link"])
                    : dl
                guard !fallbackDL.isEmpty else { continue }
                let ver = stringValue(in: entry, keys: ["version", "shortVersion", "buildVersion"])
                let resolvedVer = ver.isEmpty ? stringValue(in: raw, keys: ["version", "Version"]) : ver
                let date = stringValue(in: entry, keys: ["date", "versionDate", "releaseDate"])
                let resolvedDate = date.isEmpty ? stringValue(in: raw, keys: ["versionDate", "date"]) : date
                var size = int64Value(in: entry, keys: ["size", "sizeBytes"])
                if size == 0 { size = int64Value(in: raw, keys: ["size", "sizeBytes"]) }
                let entrySHA = stringValue(in: entry, keys: ["sha256", "sha256sum", "hash"])
                let sha = CatalogChecksum.normalizedSHA256(
                    entrySHA.isEmpty ? stringValue(in: raw, keys: ["sha256", "sha256sum", "hash"]) : entrySHA
                )
                let notes = stringValue(in: entry, keys: ["localizedDescription", "versionDescription", "changelog", "notes"])
                let normalizedVer = resolvedVer.isEmpty ? "0" : resolvedVer
                offerings.append(CatalogAppOffering(
                    id: "\(sourceID)|\(bundleID.lowercased())|\(normalizedVer)|\(fallbackDL)",
                    sourceID: sourceID,
                    sourceName: sourceName,
                    version: normalizedVer,
                    releaseDate: resolvedDate,
                    sizeBytes: size,
                    downloadURL: fallbackDL,
                    sha256: sha,
                    releaseNotes: notes
                ))
            }
        }

        if offerings.isEmpty {
            let dl = stringValue(in: raw, keys: ["downloadURL", "down", "download", "url", "link"])
            guard !dl.isEmpty else { return [] }
            let ver = stringValue(in: raw, keys: ["version", "Version"])
            let date = stringValue(in: raw, keys: ["versionDate", "date", "releaseDate"])
            let size = int64Value(in: raw, keys: ["size", "sizeBytes"])
            let sha = CatalogChecksum.normalizedSHA256(stringValue(in: raw, keys: ["sha256", "sha256sum", "hash"]))
            let notes = stringValue(in: raw, keys: ["versionDescription", "changelog"])
            let resolvedVer = ver.isEmpty ? "0" : ver
            offerings.append(CatalogAppOffering(
                id: "\(sourceID)|\(bundleID.lowercased())|\(resolvedVer)|\(dl)",
                sourceID: sourceID,
                sourceName: sourceName,
                version: resolvedVer,
                releaseDate: date,
                sizeBytes: size,
                downloadURL: dl,
                sha256: sha,
                releaseNotes: notes
            ))
        }
        return offerings
    }

    /// Merges multiple parsed feeds by case-insensitive `bundleIdentifier`, preserving all
    /// distinct offerings and sorting offerings so `defaultOffering` has the highest semantic version.
    nonisolated static func mergeCatalogFeeds(_ feeds: [ParsedRepositoryFeed]) -> [CatalogAppEntry] {
        var grouped: [String: MergedAccumulator] = [:]

        for feed in feeds {
            for app in feed.apps {
                let normalizedKey = app.bundleIdentifier
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                guard !normalizedKey.isEmpty else { continue }
                let topVersion = app.offerings.sorted(by: compareOfferingsDescending).first?.version ?? "0"
                if var existing = grouped[normalizedKey] {
                    existing.merge(with: app, candidateVersion: topVersion)
                    grouped[normalizedKey] = existing
                } else {
                    grouped[normalizedKey] = MergedAccumulator(from: app, topVersion: topVersion)
                }
            }
        }

        return grouped.values.map { $0.buildEntry() }.sorted { lhs, rhs in
            let cmp = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            if cmp != .orderedSame { return cmp == .orderedAscending }
            return lhs.bundleIdentifier.localizedCaseInsensitiveCompare(rhs.bundleIdentifier) == .orderedAscending
        }
    }

    nonisolated static func compareOfferingsDescending(_ lhs: CatalogAppOffering,
                                                       _ rhs: CatalogAppOffering) -> Bool {
        let verCmp = compareSemanticVersions(lhs.version, rhs.version)
        if verCmp != .orderedSame { return verCmp == .orderedDescending }
        if (lhs.sha256 != nil) != (rhs.sha256 != nil) { return lhs.sha256 != nil }
        if lhs.releaseDate != rhs.releaseDate { return lhs.releaseDate > rhs.releaseDate }
        let sourceCmp = lhs.sourceName.localizedCaseInsensitiveCompare(rhs.sourceName)
        if sourceCmp != .orderedSame { return sourceCmp == .orderedAscending }
        return lhs.id < rhs.id
    }

    /// Semantic version comparator supporting arbitrary dotted numeric segments, leading `v`,
    /// and prerelease suffixes (`2.0.0` > `2.0.0-beta.2` > `2.0.0-beta.1` > `1.10.0` > `1.9.0`).
    nonisolated static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let leftParsed = parseVersionTokens(lhs)
        let rightParsed = parseVersionTokens(rhs)

        let maxNumbers = max(leftParsed.numbers.count, rightParsed.numbers.count)
        for idx in 0..<maxNumbers {
            let lVal = idx < leftParsed.numbers.count ? leftParsed.numbers[idx] : 0
            let rVal = idx < rightParsed.numbers.count ? rightParsed.numbers[idx] : 0
            if lVal != rVal { return lVal < rVal ? .orderedAscending : .orderedDescending }
        }

        switch (leftParsed.prerelease.isEmpty, rightParsed.prerelease.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false):
            let maxPre = max(leftParsed.prerelease.count, rightParsed.prerelease.count)
            for idx in 0..<maxPre {
                if idx >= leftParsed.prerelease.count { return .orderedAscending }
                if idx >= rightParsed.prerelease.count { return .orderedDescending }
                let lTok = leftParsed.prerelease[idx]
                let rTok = rightParsed.prerelease[idx]
                if lTok == rTok { continue }
                if let lNum = Int(lTok), let rNum = Int(rTok) {
                    return lNum < rNum ? .orderedAscending : .orderedDescending
                }
                let cmp = lTok.localizedStandardCompare(rTok)
                if cmp != .orderedSame { return cmp }
            }
            return .orderedSame
        }
    }

    nonisolated private static func parseVersionTokens(_ raw: String) -> (numbers: [Int], prerelease: [String]) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.first == "v" || trimmed.first == "V" { trimmed.removeFirst() }
        if let plusIdx = trimmed.firstIndex(of: "+") { trimmed = String(trimmed[..<plusIdx]) }

        var corePart = trimmed
        var prePart = ""
        if let dashIdx = trimmed.firstIndex(of: "-") {
            corePart = String(trimmed[..<dashIdx])
            prePart = String(trimmed[trimmed.index(after: dashIdx)...])
        }

        var numbers: [Int] = []
        for piece in corePart.split(separator: ".", omittingEmptySubsequences: false) {
            let digitsPrefix = piece.prefix(while: \.isNumber)
            let trailing = piece.dropFirst(digitsPrefix.count)
            numbers.append(Int(digitsPrefix) ?? 0)
            if !trailing.isEmpty {
                prePart = prePart.isEmpty ? String(trailing) : "\(trailing).\(prePart)"
            }
        }
        let prerelease = prePart
            .split(whereSeparator: { $0 == "." || $0 == "-" || $0 == "_" })
            .map { $0.lowercased() }
        return (numbers, prerelease)
    }

    nonisolated static func inferCategory(explicitCategory: String?,
                                          name: String,
                                          bundleID: String,
                                          subtitle: String,
                                          description: String) -> CatalogCategory {
        if let explicitCategory {
            let lower = explicitCategory.lowercased()
            if lower.contains("emulat") || lower.contains("game") || lower.contains("console") { return .emulators }
            if lower.contains("social") || lower.contains("chat") || lower.contains("messag") { return .social }
            if lower.contains("media") || lower.contains("video") || lower.contains("music")
                || lower.contains("photo") || lower.contains("entertainment") {
                return .media
            }
            if lower.contains("dev") || lower.contains("code") || lower.contains("debug") { return .developer }
            if lower.contains("util") || lower.contains("tool") || lower.contains("productiv") { return .utilities }
        }

        let haystack = "\(name) \(bundleID) \(subtitle) \(description)".lowercased()
        if containsAny(haystack, keywords: ["emulator", "delta", "provenance", "ppsspp", "dolphin", "retroarch", "melonds", "folium", "gameboy", "nintendo", "playstation"]) {
            return .emulators
        }
        if containsAny(haystack, keywords: ["social", "reddit", "apollo", "twitter", "discord", "instagram", "mastodon", "telegram", "messenger", "enmity"]) {
            return .social
        }
        if containsAny(haystack, keywords: ["youtube", "uyou", "yattee", "spotify", "eevee", "video", "music", "player", "stream", "podcast", "vlc", "infuse", "anime", "manga"]) {
            return .media
        }
        if containsAny(haystack, keywords: ["developer", "debugger", "jit", "stikdebug", "terminal", "shell", "ish", "inspector", "mach-o", "xcode", "compiler", "git"]) {
            return .developer
        }
        return .utilities
    }

    nonisolated private static func containsAny(_ haystack: String, keywords: [String]) -> Bool {
        keywords.contains { haystack.contains($0) }
    }

    // MARK: - JSON Scalar Helpers

    nonisolated private static func stringValue(in dict: [String: Any], keys: [String]) -> String {
        for key in keys {
            if let str = dict[key] as? String, !str.isEmpty { return str }
            if let intVal = dict[key] as? Int { return String(intVal) }
            if let doubleVal = dict[key] as? Double { return String(doubleVal) }
        }
        return ""
    }

    nonisolated private static func int64Value(in dict: [String: Any], keys: [String]) -> Int64 {
        for key in keys {
            if let int64Val = dict[key] as? Int64 { return int64Val }
            if let intVal = dict[key] as? Int { return Int64(intVal) }
            if let doubleVal = dict[key] as? Double { return Int64(doubleVal) }
            if let str = dict[key] as? String, let val = Int64(str) { return val }
        }
        return 0
    }

    nonisolated private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated private static func extractScreenshots(from raw: [String: Any]) -> [String] {
        if let urls = raw["screenshotURLs"] as? [String] {
            return urls.filter { !$0.isEmpty }
        }
        if let mixed = raw["screenshots"] as? [Any] {
            return mixed.compactMap { item in
                if let str = item as? String, !str.isEmpty { return str }
                if let dict = item as? [String: Any],
                   let url = dict["imageURL"] as? String, !url.isEmpty {
                    return url
                }
                return nil
            }
        }
        return []
    }
}

private struct MergedAccumulator {
    var bundleIdentifier: String
    var name: String
    var developerName: String
    var subtitle: String
    var localizedDescription: String
    var iconURL: String?
    var tintColorHex: String?
    var screenshotURLs: [String]
    var explicitCategory: String?
    var offerings: [CatalogAppOffering]
    var bestMetadataVersion: String

    init(from app: RepositoryCatalogService.ParsedRepositoryApp, topVersion: String) {
        self.bundleIdentifier = app.bundleIdentifier
        self.name = app.name
        self.developerName = app.developerName
        self.subtitle = app.subtitle
        self.localizedDescription = app.localizedDescription
        self.iconURL = app.iconURL
        self.tintColorHex = app.tintColorHex
        self.screenshotURLs = app.screenshotURLs
        self.explicitCategory = app.explicitCategory
        self.offerings = app.offerings
        self.bestMetadataVersion = topVersion
    }

    mutating func merge(with app: RepositoryCatalogService.ParsedRepositoryApp, candidateVersion: String) {
        let newer = RepositoryCatalogService.compareSemanticVersions(
            candidateVersion,
            bestMetadataVersion
        ) == .orderedDescending

        if newer {
            bestMetadataVersion = candidateVersion
            bundleIdentifier = app.bundleIdentifier
            if !app.name.isEmpty { name = app.name }
        }
        if (developerName.isEmpty || newer) && !app.developerName.isEmpty { developerName = app.developerName }
        if (subtitle.isEmpty || newer) && !app.subtitle.isEmpty { subtitle = app.subtitle }
        if (localizedDescription.isEmpty || newer) && !app.localizedDescription.isEmpty {
            localizedDescription = app.localizedDescription
        }
        if let icon = app.iconURL, iconURL == nil || newer { iconURL = icon }
        if tintColorHex == nil, let tint = app.tintColorHex { tintColorHex = tint }
        if screenshotURLs.isEmpty && !app.screenshotURLs.isEmpty { screenshotURLs = app.screenshotURLs }
        if explicitCategory == nil, let cat = app.explicitCategory { explicitCategory = cat }
        offerings.append(contentsOf: app.offerings)
    }

    func buildEntry() -> CatalogAppEntry {
        var rankedInputs = offerings.map { offering -> CatalogAppOffering in
            var normalized = offering
            normalized.sha256 = CatalogChecksum.normalizedSHA256(offering.sha256)
            normalized.alternateSources = []
            return normalized
        }
        rankedInputs.sort(by: RepositoryCatalogService.compareOfferingsDescending)

        var deduplicated: [CatalogAppOffering] = []
        var indexByContent: [String: Int] = [:]
        for candidate in rankedInputs {
            let key: String
            if let sha256 = candidate.sha256 {
                key = "sha256|\(sha256)"
            } else {
                key = "source|\(candidate.sourceID)|\(candidate.version)|\(candidate.downloadURL)"
            }

            guard let existingIndex = indexByContent[key] else {
                indexByContent[key] = deduplicated.count
                deduplicated.append(candidate)
                continue
            }

            // Identical digests represent the same downloadable bytes even when
            // mirrors use different URLs or release labels. Keep the highest-ranked
            // offering and retain every publishing source for attribution.
            var primary = deduplicated[existingIndex]
            var sourceReferences = primary.allSources
            for source in candidate.allSources where !sourceReferences.contains(where: { $0.id == source.id }) {
                sourceReferences.append(source)
            }
            primary.alternateSources = sourceReferences.filter { $0.id != primary.sourceID }
            deduplicated[existingIndex] = primary
        }

        let ranked = deduplicated.sorted(by: RepositoryCatalogService.compareOfferingsDescending)
        let resolvedCategory = RepositoryCatalogService.inferCategory(
            explicitCategory: explicitCategory,
            name: name,
            bundleID: bundleIdentifier,
            subtitle: subtitle,
            description: localizedDescription
        )
        return CatalogAppEntry(
            bundleIdentifier: bundleIdentifier,
            name: name,
            developerName: developerName,
            subtitle: subtitle,
            localizedDescription: localizedDescription,
            iconURL: iconURL,
            tintColorHex: tintColorHex,
            screenshotURLs: screenshotURLs,
            category: resolvedCategory,
            offerings: ranked
        )
    }
}
