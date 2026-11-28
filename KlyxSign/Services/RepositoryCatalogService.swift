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

        // A URL the user typed is not necessarily a URL the network layer can use.
        // Normalise once, here, so a bare hostname becomes https rather than being
        // rejected by an AppState check that only looks for a leading "http".
        let normalised = Self.normaliseSourceURL(trimmed)
        guard let url = URL(string: normalised),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            throw CatalogError.badURL(trimmed)
        }
        await state.addSource(normalised)
        // AppState reports failures through `busy`/alerts; a source that did not appear
        // is the observable failure here. Compare against what was *stored* — the
        // normalised URL — not the raw input: a schemeless `repo.example.com` is saved
        // as `https://repo.example.com`, and matching on the raw string would reject a
        // source that was in fact added successfully.
        if !state.sources.contains(where: { $0.url == normalised }) {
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
    ///
    /// It also distinguishes *newer* from merely *different*. Plain inequality reported
    /// a source offering 1.0.0 to a device that already had 2.0.0 as "an update", which
    /// would have offered users a downgrade.
    func checkForUpdates() async -> UpdateReport {
        let apps = state.library
        guard !apps.isEmpty else { return UpdateReport(checked: 0, updates: []) }

        var updates: [RepositoryAppSummary] = []
        var compared = 0

        for app in apps {
            guard let repo = state.sources.first(where: { $0.name == app.source }) else { continue }
            for candidate in repo.apps where candidate.bundleID == app.bundleID {
                compared += 1
                if Self.isNewer(candidate.version, than: app.version) {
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

    // MARK: - Source URLs

    /// Turns what a user typed into an absolute http(s) URL.
    ///
    /// Bare hostnames get `https://`. An explicit `http://` is preserved: repository
    /// URLs are user-supplied and unknowable at build time, and App Transport Security
    /// is configured to permit them (see Config/Info.plist).
    ///
    /// The subtlety is the scheme test. Testing `hasPrefix("http")` is wrong in both
    /// directions: `httpbin.org` looks like it already has a scheme (it does not, and
    /// stays schemeless, so `URL(string:)` produces a relative path and every fetch
    /// fails), while `HTTPS://host` looks fine only if you remember to lowercase. Test
    /// for the scheme *separator* instead.
    static func normaliseSourceURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let hasScheme = trimmed.range(of: "^[A-Za-z][A-Za-z0-9+.\\-]*://", options: .regularExpression) != nil
        return hasScheme ? trimmed : "https://" + trimmed
    }

    // MARK: - Version comparison

    /// True when `candidate` is a strictly newer version than `installed`.
    ///
    /// Dotted-numeric comparison, so 1.10 is newer than 1.9 (a string compare would say
    /// the opposite) and 2.0 equals 2.0.0. Deliberately not semver-strict: repositories
    /// in the wild use "1.0", "1.0.0", "v2", dates and build numbers, and refusing to
    /// compare any of them would leave the update check silent.
    ///
    /// When either side contains a component that is not purely numeric (a `-beta`
    /// suffix, a hash, a date), it falls back to "any difference counts", which is the
    /// previous behaviour. That is the safe direction: it can nag about a rebuild, but
    /// it will not hide a real update.
    static func isNewer(_ candidate: String, than installed: String) -> Bool {
        guard let a = numericComponents(candidate), let b = numericComponents(installed) else {
            return candidate != installed
        }
        // Compare positionally, treating a missing component as zero so 2.0 == 2.0.0.
        for index in 0..<max(a.count, b.count) {
            let left = index < a.count ? a[index] : 0
            let right = index < b.count ? b[index] : 0
            if left != right { return left > right }
        }
        return false
    }

    /// Splits "1.10.2" into [1, 10, 2]. Returns nil if any component is not a plain
    /// run of digits, so the caller can fall back rather than guess.
    ///
    /// A leading "v" is accepted because repositories use it for tags.
    static func numericComponents(_ version: String) -> [Int]? {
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
