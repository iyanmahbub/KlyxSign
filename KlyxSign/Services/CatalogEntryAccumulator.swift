//
//  CatalogEntryAccumulator.swift
//  KlyxSign
//
//  Aggregates and deduplicates multi-source catalog offerings by publisher
//  SHA-256 digest and semantic version rank.
//

import Foundation
import KlyxShared

struct MergedAccumulator {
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
