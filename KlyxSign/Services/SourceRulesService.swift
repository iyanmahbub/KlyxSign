//
//  SourceRulesService.swift
//  KlyxSign/Services
//
//  `SourceRulesPort` adapter. Per-app skip/pin rules for the unified catalog.
//  Stored as one small JSON document; writes are atomic and the file is
//  re-derived if corrupt. Skip hides an app from the Discover catalog and from
//  update suggestions (enforced in `DependencyContainer.runUpdateCheck` and in
//  `DiscoverView.filteredEntries`); pin floats the app to the top of the catalog
//  and marks it with a pin badge.
//

import Foundation
import KlyxShared

@MainActor
final class SourceRulesService: SourceRulesPort {

    private struct Payload: Codable {
        var skipped: [String] = []
        var pinned: [String] = []
    }

    var onChange: (() -> Void)?

    private var payload: Payload
    private let fileURL: URL

    init(fileURL: URL = KlyxPaths.support.appendingPathComponent("source-rules.json")) {
        self.fileURL = fileURL
        self.payload = Self.load(from: fileURL) ?? Payload()
    }

    func skippedBundleIDs() -> Set<String> { Set(payload.skipped) }

    func pinnedBundleIDs() -> Set<String> { Set(payload.pinned) }

    func setSkipped(_ skipped: Bool, bundleID: String) {
        var set = Set(payload.skipped)
        if skipped { set.insert(bundleID) } else { set.remove(bundleID) }
        payload.skipped = set.sorted()
        persist()
    }

    func setPinned(_ pinned: Bool, bundleID: String) {
        var set = Set(payload.pinned)
        if pinned { set.insert(bundleID) } else { set.remove(bundleID) }
        payload.pinned = set.sorted()
        persist()
    }

    func resetAll() {
        payload = Payload()
        persist()
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            assertionFailure("SourceRulesService persist failed: \(error)")
        }
        onChange?()
    }

    nonisolated private static func load(from url: URL) -> Payload? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Payload.self, from: data)
    }
}
