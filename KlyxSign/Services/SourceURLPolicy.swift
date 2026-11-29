import Foundation

/// Shared allowlist for user-supplied source and remote-download URLs.
/// It validates URL syntax only; it does not establish publisher trust or protect
/// against a trusted host serving malicious content.
enum SourceURLPolicy {
    static let maximumURLBytes = 2_048

    static func normalize(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= maximumURLBytes,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
        let candidate = RepositoryCatalogService.normaliseSourceURL(trimmed)
        guard let url = URL(string: candidate), isAllowed(url) else { return nil }
        return url
    }

    static func isAllowed(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= maximumURLBytes,
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              url.fragment == nil else { return false }
        return true
    }
}
