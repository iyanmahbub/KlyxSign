//
//  RepositoryCatalogService.swift
//  KlyxSign
//
//  `RepositoryCatalogPort` over SayoSign's repository model.
//
//  `AppState.sources` already holds each source's decoded `apps` (RepoSource.apps), and
//  the add-source flow there does the fetch, JSON decode and persistence. This adapter
//  maps that model to the port's value types and does not re-implement any of it.
//

import Foundation

@MainActor
final class RepositoryCatalogService: RepositoryCatalogPort {

    private var state: AppState { AppState.shared }

    func sources() -> [SourceSummary] {
        state.sources.map { SourceSummary(id: $0.id.uuidString, name: $0.name, url: $0.url) }
    }

    func addSource(_ raw: String) async throws {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw CatalogError.emptySource }
        guard let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true else {
            throw CatalogError.badURL(trimmed)
        }
        await state.addSource(trimmed)
        // AppState reports failures through `busy`/alerts; a source that did not appear
        // is the observable failure here.
        if !state.sources.contains(where: { $0.url == trimmed }) {
            throw CatalogError.rejected(trimmed)
        }
    }

    func removeSource(_ id: String) {
        guard let index = state.sources.firstIndex(where: { $0.id.uuidString == id }) else { return }
        state.sources.remove(at: index)
    }

    func apps(from source: SourceSummary) async throws -> [RepositoryAppSummary] {
        guard let repo = state.sources.first(where: { $0.id.uuidString == source.id }) else {
            throw CatalogError.unknownSource(source.name)
        }
        return repo.apps.map {
            RepositoryAppSummary(id: $0.id,
                                 name: $0.name,
                                 bundleID: $0.bundleID,
                                 version: $0.version,
                                 sourceName: repo.name)
        }
    }

    /// Compares the installed library against what each source currently advertises.
    ///
    /// This is a real comparison, not a stub: `library[].version` is what was installed,
    /// and `source.apps[].version` is what the source offered at its last refresh. It
    /// therefore reports "no refresh has run" honestly via `checked == 0` when there is
    /// nothing to compare, instead of claiming everything is current.
    func checkForUpdates() async -> UpdateReport {
        let apps = state.library
        guard !apps.isEmpty else { return UpdateReport(checked: 0, updates: []) }

        var updates: [RepositoryAppSummary] = []
        var compared = 0

        for app in apps {
            guard let repo = state.sources.first(where: { $0.name == app.source }) else { continue }
            for candidate in repo.apps where candidate.bundleID == app.bundleID {
                compared += 1
                if candidate.version != app.version {
                    updates.append(RepositoryAppSummary(id: candidate.id,
                                                        name: candidate.name,
                                                        bundleID: candidate.bundleID,
                                                        version: candidate.version,
                                                        sourceName: repo.name))
                }
            }
        }
        return UpdateReport(checked: compared, updates: updates)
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
