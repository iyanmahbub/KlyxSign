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
        let candidate = normaliseGitHubShorthand(trimmed) ?? RepositoryCatalogService.normaliseSourceURL(trimmed)
        guard let url = URL(string: candidate), isAllowed(url) else { return nil }
        return url
    }

    /// `github:owner/repo` and `github:owner/repo@tag` expand to the release-asset
    /// feed GitHub serves for AltStore-style repositories:
    ///   github:owner/repo          -> releases/latest/download/source.json
    ///   github:owner/repo@v1.2.3   -> releases/download/v1.2.3/source.json
    /// Returns nil when the input is not a shorthand. Only `http(s)` output is
    /// produced; nothing here can smuggle a custom scheme past `isAllowed`.
    static func normaliseGitHubShorthand(_ raw: String) -> String? {
        guard raw.lowercased().hasPrefix("github:") else { return nil }
        let shorthand = String(raw.dropFirst("github:".count))
        let parts = shorthand.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let pathParts = parts[0].split(separator: "/", omittingEmptySubsequences: false)
        guard pathParts.count == 2 else { return nil }
        for component in pathParts {
            guard !component.isEmpty,
                  component != ".", component != "..",
                  component.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                return nil
            }
        }
        let owner = String(pathParts[0]), repo = String(pathParts[1])
        if parts.count == 2 {
            let tag = String(parts[1])
            guard !tag.isEmpty, !tag.contains("/"),
                  tag.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }) else {
                return nil
            }
            return "https://github.com/\(owner)/\(repo)/releases/download/\(tag)/source.json"
        }
        return "https://github.com/\(owner)/\(repo)/releases/latest/download/source.json"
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
