//
//  SelfUpdate.swift
//  KlyxShared
//
//  First-party release-feed models for the KlyxSign About screen. The update check
//  is informational: installation remains a user-controlled, trusted sideload flow.
//

import Foundation

public enum KlyxReleaseChannel: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case stable
    case nightly

    public var id: String { rawValue }
    public var title: String { self == .stable ? "Stable" : "Beta / Nightly" }
    public var feedURL: URL {
        URL(string: self == .stable ? Klyx.sourceFeedURL : Klyx.betaFeedURL)
            ?? URL(fileURLWithPath: "/")
    }
}

public enum KlyxSelfUpdateError: LocalizedError, Equatable, Sendable {
    case network(String)
    case httpStatus(Int)
    case feedTooLarge
    case wrongProduct
    case invalidFeed(String)

    public var errorDescription: String? {
        switch self {
        case .network(let detail):
            return "Could not reach the KlyxSign release feed: \(detail)"
        case .httpStatus(let status):
            return "The KlyxSign release feed returned HTTP \(status)."
        case .feedTooLarge:
            return "The KlyxSign release feed exceeded the 1 MiB safety limit."
        case .wrongProduct:
            return "The release feed does not identify the official KlyxSign app (\(Klyx.bundleID))."
        case .invalidFeed(let reason):
            return "The KlyxSign release feed is invalid: \(reason)"
        }
    }
}

public struct KlyxReleaseInfo: Equatable, Hashable, Sendable {
    public var version: String
    public var downloadURL: URL
    public var releaseURL: URL
    public var sha256Hex: String?
    public var minimumOS: String?
    public var publishedAt: Date?

    public init(version: String,
                downloadURL: URL,
                releaseURL: URL,
                sha256Hex: String? = nil,
                minimumOS: String? = nil,
                publishedAt: Date? = nil) {
        self.version = version
        self.downloadURL = downloadURL
        self.releaseURL = releaseURL
        self.sha256Hex = sha256Hex
        self.minimumOS = minimumOS
        self.publishedAt = publishedAt
    }
}

public struct KlyxSelfUpdateReport: Equatable, Hashable, Sendable {
    public var channel: KlyxReleaseChannel
    public var installedVersion: String
    public var release: KlyxReleaseInfo?
    public var checkedAt: Date

    public var isCurrent: Bool { release?.version == installedVersion }

    /// `nil` means the two release formats cannot be ordered safely (for example,
    /// comparing a nightly build identifier with a stable SemVer version).
    public var isNewer: Bool? {
        guard let release else { return nil }
        return KlyxReleaseVersion.isNewer(release.version, than: installedVersion)
    }

    public init(channel: KlyxReleaseChannel,
                installedVersion: String,
                release: KlyxReleaseInfo?,
                checkedAt: Date = Date()) {
        self.channel = channel
        self.installedVersion = installedVersion
        self.release = release
        self.checkedAt = checkedAt
    }
}

/// Conservative ordering for stable SemVer and KlyxSign's `nightly.YYYYMMDD+hash`
/// version form. Unknown formats remain unordered instead of being guessed newer.
public enum KlyxReleaseVersion {

    public static func isNewer(_ candidate: String, than installed: String) -> Bool? {
        if candidate == installed { return false }
        if let candidateNightly = nightlyDate(candidate),
           let installedNightly = nightlyDate(installed) {
            if candidateNightly != installedNightly { return candidateNightly > installedNightly }
            return nil
        }
        guard let candidateSemVer = semVer(candidate),
              let installedSemVer = semVer(installed) else { return nil }
        for index in 0..<3 where candidateSemVer.core[index] != installedSemVer.core[index] {
            return candidateSemVer.core[index] > installedSemVer.core[index]
        }
        switch (candidateSemVer.prerelease, installedSemVer.prerelease) {
        case (nil, nil): return false
        case (nil, .some): return true
        case (.some, nil): return false
        case let (.some(candidate), .some(installed)):
            return prereleaseIsNewer(candidate, than: installed)
        }
    }

    private struct SemanticVersion {
        var core: [Int]
        var prerelease: [String]?
    }

    private static func semVer(_ raw: String) -> SemanticVersion? {
        let withoutBuild = raw.split(separator: "+", maxSplits: 1, omittingEmptySubsequences: false)[0]
        let version = withoutBuild.hasPrefix("v") ? String(withoutBuild.dropFirst()) : String(withoutBuild)
        let fields = version.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let core = fields[0].split(separator: ".", omittingEmptySubsequences: false)
        guard core.count == 3,
              let major = Int(core[0]), let minor = Int(core[1]), let patch = Int(core[2]),
              major >= 0, minor >= 0, patch >= 0 else { return nil }
        let prerelease: [String]?
        if fields.count == 2 {
            let identifiers = fields[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-")
            guard !identifiers.isEmpty,
                  identifiers.allSatisfy({ identifier in
                      !identifier.isEmpty && identifier.unicodeScalars.allSatisfy({ allowed.contains($0) })
                  }) else {
                return nil
            }
            prerelease = identifiers
        } else {
            prerelease = nil
        }
        return SemanticVersion(core: [major, minor, patch], prerelease: prerelease)
    }

    private static func prereleaseIsNewer(_ candidate: [String], than installed: [String]) -> Bool {
        for index in 0..<min(candidate.count, installed.count) {
            let lhs = candidate[index]
            let rhs = installed[index]
            if lhs == rhs { continue }
            let lhsNumber = UInt64(lhs)
            let rhsNumber = UInt64(rhs)
            switch (lhsNumber, rhsNumber) {
            case let (.some(left), .some(right)):
                return left > right
            case (.some, .none):
                return false
            case (.none, .some):
                return true
            case (.none, .none):
                return lhs > rhs
            }
        }
        return candidate.count > installed.count
    }

    private static func nightlyDate(_ raw: String) -> String? {
        guard raw.hasPrefix("nightly.") else { return nil }
        let value = String(raw.dropFirst("nightly.".count))
        let date = String(value.prefix(8))
        guard date.count == 8, date.allSatisfy(\.isNumber) else { return nil }
        let suffix = value.dropFirst(8)
        guard suffix.isEmpty || suffix.first == "+" else { return nil }
        return date
    }
}
