//
//  GuestSandboxBackupService.swift
//  KlyxSign/Storage
//
//  `GuestContainerPort` adapter implementing per-guest container sandbox export & restore.
//
//  Packages a guest app's isolated `Documents/` and `Library/` (excluding ephemeral
//  `Library/Caches/`, `Caches/`, and `tmp/`) into a portable `.klyxappbackup` ZIP archive
//  containing `backup-manifest.json` (bundle ID, guest ID, timestamp, file count, and
//  per-file SHA-256 checksums).
//
//  Before restoring, validates archive structure, format version, bundle ID compatibility,
//  exact file count, and every SHA-256 checksum in an isolated staging area, then swaps
//  the target guest's `Documents/` and `Library/` safely without touching signing keys,
//  `KlyxContainerInfo.plist`, or any other guest container.
//

import Foundation
import KlyxShared

@MainActor
final class GuestSandboxBackupService: GuestContainerPort, ObservableObject {

    struct ResolvedGuestTarget: Sendable {
        var guestID: String
        var bundleID: String
        var sandboxRootURL: URL
    }

    typealias TargetResolver = @MainActor (String) throws -> ResolvedGuestTarget

    static let manifestFileName = "backup-manifest.json"
    static let backupFileExtension = "klyxappbackup"
    static let allowedTopLevelDirectories: Set<String> = ["Documents", "Library"]

    @Published private(set) var isWorking = false
    var onChange: (() -> Void)?

    private let targetResolver: TargetResolver
    private let exportDirectory: URL
    private let workDirectory: URL
    private let now: () -> Date

    init(targetResolver: TargetResolver? = nil,
         exportDirectory: URL = KlyxPaths.sandboxBackups,
         workDirectory: URL = KlyxPaths.work,
         now: @escaping () -> Date = { Date() }) {
        self.targetResolver = targetResolver ?? Self.liveTargetResolver
        self.exportDirectory = exportDirectory
        self.workDirectory = workDirectory
        self.now = now
    }

    // MARK: - GuestContainerPort

    func exportGuestSandbox(guestID: String) async throws -> URL {
        let target = try targetResolver(guestID)
        isWorking = true
        onChange?()
        defer {
            isWorking = false
            onChange?()
        }

        let exportDir = exportDirectory
        let workRoot = workDirectory
        let timestamp = now()

        return try await Task.detached(priority: .userInitiated) {
            try Self.exportSandboxDirectory(
                sandboxRoot: target.sandboxRootURL,
                guestID: target.guestID,
                bundleID: target.bundleID,
                timestamp: timestamp,
                exportDirectory: exportDir,
                workDirectory: workRoot
            )
        }.value
    }

    @discardableResult
    func restoreGuestSandbox(archiveURL: URL,
                             toGuestID guestID: String) async throws -> GuestSandboxRestoreReport {
        let target = try targetResolver(guestID)
        let workRoot = workDirectory
        let stagedArchive = try await SecurityScopedInboxCopy.copyAsync(from: archiveURL, into: workRoot)
        defer { try? FileManager.default.removeItem(at: stagedArchive) }

        isWorking = true
        onChange?()
        defer {
            isWorking = false
            onChange?()
        }

        return try await Task.detached(priority: .userInitiated) {
            try Self.restoreSandboxDirectory(
                from: stagedArchive,
                into: target.sandboxRootURL,
                expectedGuestID: target.guestID,
                expectedBundleID: target.bundleID,
                workDirectory: workRoot
            )
        }.value
    }

    // MARK: - Live GuestRuntimeStore Resolution

    static func liveTargetResolver(_ guestID: String) throws -> ResolvedGuestTarget {
        let store = GuestRuntimeStore.shared
        if store.allApps.isEmpty {
            store.reloadFromDisk()
        }
        guard let info = store.allApps.first(where: {
            $0.relativeBundlePath == guestID || $0.bundleIdentifier() == guestID
        }) else {
            throw GuestSandboxBackupError.guestNotFound(guestID)
        }

        let bundleID = info.bundleIdentifier() ?? ""
        guard !bundleID.isEmpty, bundleID != "Unknown" else {
            throw GuestSandboxBackupError.guestNotFound(guestID)
        }

        let resolvedGuestID = info.relativeBundlePath
        let dataFolder: String
        if let existingUUID = info.dataUUID, !existingUUID.isEmpty {
            dataFolder = existingUUID
        } else {
            let generated = UUID().uuidString
            info.dataUUID = generated
            info.save()
            dataFolder = generated
        }

        let baseDataPath = info.isShared ? GuestContainerPaths.sharedDataPath : GuestContainerPaths.dataPath
        let sandboxURL = baseDataPath.appendingPathComponent(dataFolder, isDirectory: true)
        try FileManager.default.createDirectory(at: sandboxURL, withIntermediateDirectories: true)

        return ResolvedGuestTarget(
            guestID: resolvedGuestID,
            bundleID: bundleID,
            sandboxRootURL: sandboxURL
        )
    }
}
