//
//  KeptOriginalsStore.swift
//  KlyxSign/Storage
//
//  Immutable cache of unmodified original IPAs (`keptOriginals/`) with SHA-256
//  integrity metadata, configurable storage cap, LRU eviction of unpinned items,
//  and per-app `SavedAppSigningRecipe` persistence for 1-Tap In-Place Refresh.
//

import CryptoKit
import Foundation
import KlyxShared

@MainActor
final class KeptOriginalsStore: KeptOriginalsPort, ObservableObject {

    static let settingsStorageKey = "klyx.keptOriginals.settings.v1"
    private static let indexFileName = "index.json"
    private static let recipesFileName = "recipes.json"

    @Published private(set) var settings: KeptOriginalsSettings
    @Published private(set) var cachedEntries: [KeptOriginalEntry] = []
    private var savedRecipes: [String: SavedAppSigningRecipe] = [:]

    var onChange: (() -> Void)?

    private let rootDirectory: URL
    private let defaults: UserDefaults
    private let now: () -> Date

    init(rootDirectory: URL = KlyxPaths.keptOriginals,
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = Date.init) {
        self.rootDirectory = rootDirectory
        self.defaults = defaults
        self.now = now
        self.settings = Self.loadSettings(from: defaults)
        try? FileManager.default.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        self.cachedEntries = Self.loadIndex(from: rootDirectory)
        self.savedRecipes = Self.loadRecipes(from: rootDirectory)
        pruneMissingFilesOnDisk()
    }

    var keepOriginalIPAs: Bool {
        get { settings.keepOriginalIPAs }
        set {
            var updated = settings
            updated.keepOriginalIPAs = newValue
            updateSettings(updated)
        }
    }

    var keptOriginalsStorageCapBytes: Int64 {
        get { settings.keptOriginalsStorageCapBytes }
        set {
            var updated = settings
            updated.keptOriginalsStorageCapBytes = max(0, newValue)
            updateSettings(updated)
        }
    }

    func updateSettings(_ newSettings: KeptOriginalsSettings) {
        var sanitized = newSettings
        sanitized.keptOriginalsStorageCapBytes = max(0, sanitized.keptOriginalsStorageCapBytes)
        guard sanitized != settings else { return }
        settings = sanitized
        persistSettings()
        evictToFit(additionalBytes: 0)
        persistIndex()
        notifyChange()
    }

    func entries() -> [KeptOriginalEntry] {
        pruneMissingFilesOnDisk()
        return cachedEntries.sorted { lhs, rhs in
            if lhs.isPinned != rhs.isPinned { return lhs.isPinned && !rhs.isPinned }
            return lhs.lastAccessedAt > rhs.lastAccessedAt
        }
    }

    func usageSummary() -> KeptOriginalsUsageSummary {
        pruneMissingFilesOnDisk()
        let used = cachedEntries.reduce(Int64(0)) { $0 + $1.sizeBytes }
        let pinned = cachedEntries.filter(\.isPinned).count
        return KeptOriginalsUsageSummary(
            keepOriginalIPAs: settings.keepOriginalIPAs,
            usedBytes: used,
            capBytes: settings.keptOriginalsStorageCapBytes,
            itemCount: cachedEntries.count,
            pinnedCount: pinned
        )
    }

    func setPinned(_ pinned: Bool, id: UUID) {
        guard let idx = cachedEntries.firstIndex(where: { $0.id == id }) else { return }
        guard cachedEntries[idx].isPinned != pinned else { return }
        cachedEntries[idx].isPinned = pinned
        if !pinned {
            evictToFit(additionalBytes: 0)
        }
        persistIndex()
        notifyChange()
    }

    func clearKeptOriginals() {
        let fm = FileManager.default
        for entry in cachedEntries {
            removeFile(at: fileURL(for: entry))
        }
        if let files = try? fm.contentsOfDirectory(at: rootDirectory, includingPropertiesForKeys: nil) {
            for item in files where item.pathExtension.lowercased() == "ipa" || item.pathExtension.lowercased() == "tmp" {
                removeFile(at: item)
            }
        }
        cachedEntries.removeAll()
        persistIndex()
        notifyChange()
    }

    // MARK: - Storing & Resolving Originals

    /// Stores an immutable copy of `sourceURL` inside `keptOriginals/` with SHA-256 metadata.
    /// Evicts oldest unpinned entries (LRU by `lastAccessedAt`) when exceeding the storage cap.
    @discardableResult
    func storeOriginal(from sourceURL: URL,
                       bundleID: String,
                       displayName: String,
                       version: String,
                       isPinned: Bool = false) throws -> KeptOriginalEntry? {
        guard settings.keepOriginalIPAs else { return nil }
        let fm = FileManager.default
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        pruneMissingFilesOnDisk()

        let stagingURL = rootDirectory.appendingPathComponent("stage-\(UUID().uuidString).tmp")
        defer { removeFile(at: stagingURL) }

        let copied = try Self.copyAndDigest(from: sourceURL, to: stagingURL)
        let timestamp = now()

        if let existingIdx = cachedEntries.firstIndex(where: { $0.sha256Hex == copied.sha256Hex }) {
            let existingURL = fileURL(for: cachedEntries[existingIdx])
            if let existingDigest = try? Self.computeSHA256(of: existingURL),
               existingDigest.hex == copied.sha256Hex {
                if !bundleID.isEmpty { cachedEntries[existingIdx].bundleID = bundleID }
                if !displayName.isEmpty { cachedEntries[existingIdx].displayName = displayName }
                if !version.isEmpty { cachedEntries[existingIdx].version = version }
                if isPinned { cachedEntries[existingIdx].isPinned = true }
                cachedEntries[existingIdx].lastAccessedAt = timestamp
                persistIndex()
                notifyChange()
                return cachedEntries[existingIdx]
            }
            removeFile(at: existingURL)
            cachedEntries.remove(at: existingIdx)
        }

        let pinnedBytes = cachedEntries.filter(\.isPinned).reduce(Int64(0)) { $0 + $1.sizeBytes }
        let maxAvailable = settings.keptOriginalsStorageCapBytes - pinnedBytes
        guard copied.sizeBytes <= maxAvailable else {
            throw KeptOriginalsError.itemExceedsCap(
                itemBytes: copied.sizeBytes,
                availableBytes: max(0, maxAvailable)
            )
        }

        evictToFit(additionalBytes: copied.sizeBytes)

        let fileName = "\(copied.sha256Hex).ipa"
        let destinationURL = rootDirectory.appendingPathComponent(fileName)
        removeFile(at: destinationURL)
        try fm.moveItem(at: stagingURL, to: destinationURL)
        try? fm.setAttributes([.posixPermissions: 0o444], ofItemAtPath: destinationURL.path)

        let entry = KeptOriginalEntry(
            id: UUID(),
            bundleID: bundleID,
            displayName: displayName.isEmpty ? bundleID : displayName,
            version: version,
            fileName: fileName,
            sha256Hex: copied.sha256Hex,
            sizeBytes: copied.sizeBytes,
            createdAt: timestamp,
            lastAccessedAt: timestamp,
            isPinned: isPinned
        )
        cachedEntries.append(entry)
        persistIndex()
        notifyChange()
        return entry
    }

    /// Best-effort cache write used during normal sign/import flows so signing still
    /// succeeds even when a user sets a tiny storage cap smaller than the IPA.
    @discardableResult
    func storeOriginalIfEnabled(from sourceURL: URL,
                                bundleID: String,
                                displayName: String,
                                version: String) -> KeptOriginalEntry? {
        try? storeOriginal(
            from: sourceURL,
            bundleID: bundleID,
            displayName: displayName,
            version: version
        )
    }

    /// Resolves and SHA-256-verifies a kept original IPA, updating its LRU `lastAccessedAt`.
    func resolveOriginal(sha256Hex: String?,
                         bundleID: String,
                         appID: String = "",
                         appName: String = "") throws -> VerifiedKeptOriginal {
        let candidateIndex: Int?
        if let sha256Hex, !sha256Hex.isEmpty,
           let exactIdx = cachedEntries.firstIndex(where: { $0.sha256Hex == sha256Hex }) {
            candidateIndex = exactIdx
        } else {
            candidateIndex = cachedEntries
                .enumerated()
                .filter { $0.element.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame }
                .max { $0.element.lastAccessedAt < $1.element.lastAccessedAt }?
                .offset
        }

        let resolvedName = appName.isEmpty ? bundleID : appName
        guard let idx = candidateIndex else {
            throw AppRefreshError.originalMissing(appID: appID, appName: resolvedName, bundleID: bundleID)
        }

        let entry = cachedEntries[idx]
        let url = fileURL(for: entry)
        guard FileManager.default.fileExists(atPath: url.path) else {
            cachedEntries.remove(at: idx)
            persistIndex()
            notifyChange()
            throw AppRefreshError.originalMissing(appID: appID, appName: resolvedName, bundleID: bundleID)
        }

        guard let digest = try? Self.computeSHA256(of: url), digest.hex == entry.sha256Hex else {
            removeFile(at: url)
            cachedEntries.remove(at: idx)
            persistIndex()
            notifyChange()
            throw AppRefreshError.originalCorrupted(appID: appID, appName: resolvedName, bundleID: bundleID)
        }

        cachedEntries[idx].lastAccessedAt = now()
        let updatedEntry = cachedEntries[idx]
        persistIndex()
        notifyChange()
        return VerifiedKeptOriginal(
            entry: updatedEntry,
            reviewedIPA: ReviewedIPA(url: url, sha256: digest.raw)
        )
    }

    func hasOriginal(sha256Hex: String?, bundleID: String) -> Bool {
        let fm = FileManager.default
        if let sha256Hex, !sha256Hex.isEmpty,
           let match = cachedEntries.first(where: { $0.sha256Hex == sha256Hex }),
           fm.fileExists(atPath: fileURL(for: match).path) {
            return true
        }
        return cachedEntries.contains { entry in
            entry.bundleID.caseInsensitiveCompare(bundleID) == .orderedSame
                && fm.fileExists(atPath: fileURL(for: entry).path)
        }
    }

    func fileURL(for entry: KeptOriginalEntry) -> URL {
        rootDirectory.appendingPathComponent(entry.fileName)
    }

    // MARK: - Saved Signing Recipes

    func saveRecipe(_ recipe: SavedAppSigningRecipe) {
        savedRecipes[recipe.appID] = recipe
        persistRecipes()
        notifyChange()
    }

    func recipe(forAppID appID: String, fallbackBundleID: String? = nil) -> SavedAppSigningRecipe? {
        if let direct = savedRecipes[appID] {
            return direct
        }
        guard let fallbackBundleID, !fallbackBundleID.isEmpty else { return nil }
        return savedRecipes.values
            .filter {
                $0.effectiveBundleID.caseInsensitiveCompare(fallbackBundleID) == .orderedSame
                    || $0.originalBundleID.caseInsensitiveCompare(fallbackBundleID) == .orderedSame
            }
            .max { $0.updatedAt < $1.updatedAt }
    }

    func removeRecipe(appID: String) {
        guard savedRecipes.removeValue(forKey: appID) != nil else { return }
        persistRecipes()
        notifyChange()
    }

    // MARK: - LRU Eviction & Integrity Helpers

    private func evictToFit(additionalBytes: Int64) {
        let cap = settings.keptOriginalsStorageCapBytes
        var currentTotal = cachedEntries.reduce(Int64(0)) { $0 + $1.sizeBytes }
        guard currentTotal + additionalBytes > cap else { return }

        let evictableIDs = cachedEntries
            .filter { !$0.isPinned }
            .sorted { lhs, rhs in
                if lhs.lastAccessedAt != rhs.lastAccessedAt {
                    return lhs.lastAccessedAt < rhs.lastAccessedAt
                }
                return lhs.createdAt < rhs.createdAt
            }
            .map(\.id)

        for entryID in evictableIDs {
            guard currentTotal + additionalBytes > cap else { break }
            guard let idx = cachedEntries.firstIndex(where: { $0.id == entryID }) else { continue }
            let victim = cachedEntries.remove(at: idx)
            removeFile(at: fileURL(for: victim))
            currentTotal -= victim.sizeBytes
        }
    }

    private func pruneMissingFilesOnDisk() {
        let fm = FileManager.default
        let beforeCount = cachedEntries.count
        cachedEntries.removeAll { !fm.fileExists(atPath: fileURL(for: $0).path) }
        if cachedEntries.count != beforeCount {
            persistIndex()
        }
    }

    private func removeFile(at url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        try? fm.removeItem(at: url)
    }

    private func persistSettings() {
        if let encoded = try? JSONEncoder().encode(settings) {
            defaults.set(encoded, forKey: Self.settingsStorageKey)
        }
    }

    private func persistIndex() {
        let indexURL = rootDirectory.appendingPathComponent(Self.indexFileName)
        if let data = try? JSONEncoder().encode(cachedEntries) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }

    private func persistRecipes() {
        let url = rootDirectory.appendingPathComponent(Self.recipesFileName)
        if let data = try? JSONEncoder().encode(savedRecipes) {
            try? data.write(to: url, options: .atomic)
        }
    }

    private func notifyChange() {
        objectWillChange.send()
        onChange?()
    }
}

extension KeptOriginalsStore {

    private static func loadSettings(from defaults: UserDefaults) -> KeptOriginalsSettings {
        guard let data = defaults.data(forKey: settingsStorageKey),
              let decoded = try? JSONDecoder().decode(KeptOriginalsSettings.self, from: data) else {
            return KeptOriginalsSettings()
        }
        return decoded
    }

    private static func loadIndex(from directory: URL) -> [KeptOriginalEntry] {
        let url = directory.appendingPathComponent(indexFileName)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([KeptOriginalEntry].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func loadRecipes(from directory: URL) -> [String: SavedAppSigningRecipe] {
        let url = directory.appendingPathComponent(recipesFileName)
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode([String: SavedAppSigningRecipe].self, from: data) else {
            return [:]
        }
        return decoded
    }

    nonisolated static func computeSHA256(of fileURL: URL) throws -> (raw: Data, hex: String) {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        let raw = Data(hasher.finalize())
        return (raw, hexString(from: raw))
    }

    nonisolated static func hexString(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func copyAndDigest(from sourceURL: URL,
                                                  to destinationURL: URL) throws -> CopiedOriginalDigest {
        let fm = FileManager.default
        guard sourceURL.isFileURL,
              try sourceURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw KeptOriginalsError.unreadableSource
        }
        guard fm.createFile(atPath: destinationURL.path, contents: nil) else {
            throw KeptOriginalsError.unreadableSource
        }
        let input = try FileHandle(forReadingFrom: sourceURL)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: destinationURL)
        defer { try? output.close() }

        var hasher = SHA256()
        var totalBytes: Int64 = 0
        let maxBytes = Int64(2) * 1024 * 1024 * 1024
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            totalBytes += Int64(chunk.count)
            guard totalBytes <= maxBytes else {
                throw KeptOriginalsError.unreadableSource
            }
            try output.write(contentsOf: chunk)
            hasher.update(data: chunk)
        }
        try output.synchronize()
        let raw = Data(hasher.finalize())
        return CopiedOriginalDigest(
            sha256Data: raw,
            sha256Hex: hexString(from: raw),
            sizeBytes: totalBytes
        )
    }
}

struct VerifiedKeptOriginal: Equatable {
    let entry: KeptOriginalEntry
    let reviewedIPA: ReviewedIPA
}

private struct CopiedOriginalDigest {
    let sha256Data: Data
    let sha256Hex: String
    let sizeBytes: Int64
}

enum KeptOriginalsError: LocalizedError, Equatable {
    case unreadableSource
    case itemExceedsCap(itemBytes: Int64, availableBytes: Int64)

    var errorDescription: String? {
        switch self {
        case .unreadableSource:
            return "Could not read the source IPA file for caching."
        case .itemExceedsCap(let itemBytes, let availableBytes):
            let itemLabel = KeptOriginalsSettings.formatBytes(itemBytes)
            let capLabel = KeptOriginalsSettings.formatBytes(availableBytes)
            return "Original IPA (\(itemLabel)) exceeds available Kept Originals storage cap (\(capLabel))."
        }
    }
}
