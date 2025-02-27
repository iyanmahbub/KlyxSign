//
//  ContainerPorts.swift
//  KlyxShared
//
//  Container and guest-runtime contracts: Guest summaries, sandbox backup models, crash guard state, and container ports.
//  Public declarations retain the source-compatible KlyxShared contract.
//

import Foundation

/// A guest application that exists inside KlyxSign's container storage.
public struct GuestAppSummary: Identifiable, Hashable, Sendable {
    /// Stable identity: the guest's relative bundle path.
    public var id: String
    public var bundleID: String
    public var displayName: String
    public var version: String = ""
    public var isRunning: Bool
    /// True when tweak injection is armed for this app (i.e. not in Safe Mode).
    public var tweaksEnabled: Bool
    /// Names of configured `.dylib` / `.deb` tweaks attached to this guest.
    public var configuredTweaks: [String] = []
    /// Per-app flag activated after rapid consecutive crashes with tweaks armed.
    public var tweakSafeModeEnabled: Bool = false
    /// Consecutive launches with tweaks armed that terminated within the rapid-crash threshold.
    public var consecutiveRapidCrashCount: Int = 0

    public init(id: String,
                bundleID: String,
                displayName: String,
                version: String = "",
                isRunning: Bool,
                tweaksEnabled: Bool,
                configuredTweaks: [String] = [],
                tweakSafeModeEnabled: Bool = false,
                consecutiveRapidCrashCount: Int = 0) {
        self.id = id
        self.bundleID = bundleID
        self.displayName = displayName
        self.version = version
        self.isRunning = isRunning
        self.tweaksEnabled = tweaksEnabled
        self.configuredTweaks = configuredTweaks
        self.tweakSafeModeEnabled = tweakSafeModeEnabled
        self.consecutiveRapidCrashCount = consecutiveRapidCrashCount
    }
}

/// Guest execution and container storage. Implemented by `ContainerRuntimeService`.
public protocol ContainerRuntimePort: AnyObject {
    func guests() -> [GuestAppSummary]
    /// Launches a guest. Returns immediately; success or failure arrives on the
    /// next `guests()` read or through `SafeModePort`.
    func launch(_ id: String) async throws
    /// Launches a guest for a single session with `.dylib` / `.deb` tweak injection
    /// skipped while keeping its configured tweaks intact so individual `.dylib`s can
    /// be toggled off cleanly.
    func launchWithoutTweaks(_ id: String) async throws
    func stopAll()
    /// Synchronously stages a picker/deep-link URL into app-owned storage while its
    /// security scope is live. Call this in the picker callback before starting a Task.
    func stageIncomingFile(from picked: URL) throws -> URL
    /// Stages a picked file under a unique app-owned name so it cannot overwrite another handoff.
    func stageUniqueIncomingFile(from picked: URL) throws -> URL
    /// Removes a one-shot staged IPA after cancellation or successful handoff. Content-addressed download cache entries are retained.
    func discardStagedIPA(_ url: URL)
    /// Removes an app-owned staging copy such as a credential file; never deletes the provider's original.
    func discardStagedFile(_ url: URL)
    /// Copies a picked IPA into app-owned staging. Kept async for existing routing callers.
    func importIPA(from picked: URL) async throws -> URL
    /// Installs an IPA as a container guest: unpacks it and registers the .app
    /// under the guest roots so `launch(_:)` can run it in-process.
    func importGuest(from input: ReviewedIPA) async throws -> GuestAppSummary
    func setTweaksEnabled(_ enabled: Bool, for guest: String)
    func setIndividualTweakEnabled(_ enabled: Bool, tweakName: String, for guest: String)
}

/// Integrity record for one file inside a `.klyxappbackup` archive.
public struct GuestSandboxBackupFileRecord: Codable, Equatable, Hashable, Sendable {
    public var relativePath: String
    public var sizeBytes: Int64
    public var sha256Hex: String

    public init(relativePath: String,
                sizeBytes: Int64,
                sha256Hex: String) {
        self.relativePath = relativePath
        self.sizeBytes = sizeBytes
        self.sha256Hex = sha256Hex
    }
}

/// Portable `backup-manifest.json` written to the root of every `.klyxappbackup` ZIP.
public struct GuestSandboxBackupManifest: Codable, Equatable, Hashable, Sendable {
    public static let currentFormatVersion = 1

    public var formatVersion: Int = GuestSandboxBackupManifest.currentFormatVersion
    public var bundleID: String
    public var guestID: String
    public var timestamp: Date
    public var fileCount: Int
    public var files: [GuestSandboxBackupFileRecord]

    public var totalBytes: Int64 {
        files.reduce(Int64(0)) { $0 + $1.sizeBytes }
    }

    public init(formatVersion: Int = GuestSandboxBackupManifest.currentFormatVersion,
                bundleID: String,
                guestID: String,
                timestamp: Date,
                fileCount: Int,
                files: [GuestSandboxBackupFileRecord]) {
        self.formatVersion = formatVersion
        self.bundleID = bundleID
        self.guestID = guestID
        self.timestamp = timestamp
        self.fileCount = fileCount
        self.files = files
    }
}

/// Outcome returned when restoring a `.klyxappbackup` archive into a guest container.
public struct GuestSandboxRestoreReport: Equatable, Hashable, Sendable {
    public var guestID: String
    public var bundleID: String
    public var restoredFileCount: Int
    public var restoredBytes: Int64
    public var backupTimestamp: Date

    public var formattedBytes: String {
        ByteCountFormatter.string(fromByteCount: max(0, restoredBytes), countStyle: .file)
    }

    public init(guestID: String,
                bundleID: String,
                restoredFileCount: Int,
                restoredBytes: Int64,
                backupTimestamp: Date) {
        self.guestID = guestID
        self.bundleID = bundleID
        self.restoredFileCount = restoredFileCount
        self.restoredBytes = restoredBytes
        self.backupTimestamp = backupTimestamp
    }
}

public enum GuestSandboxBackupError: LocalizedError, Equatable, Sendable {
    case guestNotFound(String)
    case sandboxMissing(String)
    case invalidArchive(String)
    case missingManifest
    case unsupportedFormatVersion(Int)
    case bundleIDMismatch(expected: String, actual: String)
    case fileCountMismatch(expected: Int, actual: Int)
    case unexpectedEntry(String)
    case missingExpectedFile(String)
    case checksumMismatch(path: String, expected: String, actual: String)
    case archiveFailed(String)

    public var errorDescription: String? {
        switch self {
        case .guestNotFound(let id):
            return "No guest app matches \(id)."
        case .sandboxMissing(let id):
            return "No container sandbox directory exists yet for \(id)."
        case .invalidArchive(let reason):
            return "Invalid .klyxappbackup archive: \(reason)"
        case .missingManifest:
            return "This archive is missing backup-manifest.json."
        case .unsupportedFormatVersion(let version):
            return "Backup format version \(version) is not supported by this version of KlyxSign."
        case .bundleIDMismatch(let expected, let actual):
            return "Backup bundle ID (\(actual)) does not match target guest (\(expected))."
        case .fileCountMismatch(let expected, let actual):
            return "Backup manifest expects \(expected) file(s), but archive contains \(actual)."
        case .unexpectedEntry(let path):
            return "Archive contains an unexpected or disallowed path (\(path))."
        case .missingExpectedFile(let path):
            return "Archive is missing declared file \(path)."
        case .checksumMismatch(let path, _, _):
            return "SHA-256 verification failed for \(path). Restore aborted without modifying app data."
        case .archiveFailed(let reason):
            return reason
        }
    }
}

/// Per-app rapid-crash tracking and Safe-Mode launch state for apps with `.dylib`/`.deb` tweaks.
public struct TweakCrashGuardRecord: Codable, Equatable, Hashable, Sendable {
    public static let rapidCrashWindowSeconds: TimeInterval = 5.0
    public static let crashLoopThreshold = 2

    public var appIdentifier: String
    public var bundleID: String
    public var displayName: String
    public var hasInjectedTweaks: Bool
    public var tweakSafeModeEnabled: Bool = false
    public var consecutiveRapidCrashCount: Int = 0
    public var activeLaunchStartedAt: Date?
    public var skipTweaksForNextLaunch: Bool = false
    public var lastCrashAt: Date?

    public var promptTitle: String {
        "Safe Mode Available — Launch Without Tweaks"
    }

    public var promptMessage: String {
        "\(displayName) terminated within \(Int(Self.rapidCrashWindowSeconds)) seconds of launch \(consecutiveRapidCrashCount) times in a row while tweaks were active. Launch without tweaks for this session so you can toggle faulty .dylib tweaks off cleanly."
    }

    public init(appIdentifier: String,
                bundleID: String,
                displayName: String,
                hasInjectedTweaks: Bool,
                tweakSafeModeEnabled: Bool = false,
                consecutiveRapidCrashCount: Int = 0,
                activeLaunchStartedAt: Date? = nil,
                skipTweaksForNextLaunch: Bool = false,
                lastCrashAt: Date? = nil) {
        self.appIdentifier = appIdentifier
        self.bundleID = bundleID
        self.displayName = displayName
        self.hasInjectedTweaks = hasInjectedTweaks
        self.tweakSafeModeEnabled = tweakSafeModeEnabled
        self.consecutiveRapidCrashCount = consecutiveRapidCrashCount
        self.activeLaunchStartedAt = activeLaunchStartedAt
        self.skipTweaksForNextLaunch = skipTweaksForNextLaunch
        self.lastCrashAt = lastCrashAt
    }
}

/// Per-guest container sandbox backup & restore port. Implemented by `GuestSandboxBackupService`.
@MainActor
public protocol GuestContainerPort: AnyObject {
    var isWorking: Bool { get }
    var onChange: (() -> Void)? { get set }
    func exportGuestSandbox(guestID: String) async throws -> URL
    @discardableResult
    func restoreGuestSandbox(archiveURL: URL, toGuestID guestID: String) async throws -> GuestSandboxRestoreReport
}

/// Per-app rapid-crash loop detector and Safe-Mode launch coordinator for tweaked apps.
/// Implemented by `TweakCrashGuardService`.
@MainActor
public protocol TweakCrashGuardPort: AnyObject {
    var onChange: (() -> Void)? { get set }
    func record(for appIdentifier: String) -> TweakCrashGuardRecord?
    func flaggedRecords() -> [TweakCrashGuardRecord]
    func noteLaunchStarted(appIdentifier: String, bundleID: String, displayName: String, hasInjectedTweaks: Bool, at date: Date)
    @discardableResult
    func noteProcessTerminated(appIdentifier: String, at date: Date) -> TweakCrashGuardRecord?
    func noteLaunchSurvivedThreshold(appIdentifier: String)
    func armSafeLaunchWithoutTweaks(for appIdentifier: String)
    func consumeSafeLaunchBypass(for appIdentifier: String) -> Bool
    func setTweakSafeModeEnabled(_ enabled: Bool, for appIdentifier: String)
    func clearCrashLoop(for appIdentifier: String)
}

/// Safe Mode: launch bookkeeping plus the user-facing override. Implemented by
/// `SafeModeGuard` in App/ (it spans process lifetime, so it is a singleton).
public protocol SafeModePort: AnyObject {
    var isActive: Bool { get }
    var faultingGuestName: String? { get }
    /// Whether the Safe Mode banner should be shown. Separate from `isActive`:
    /// "Keep off" keeps tweak injection disabled while hiding the banner.
    var isBannerVisible: Bool { get }
    func setActive(_ active: Bool)
    /// Hides the banner without touching the tweak-injection switch.
    func dismissBanner()
    /// Called by the runtime right before a launch; records that a session began.
    func noteLaunch(bundleID: String, guestName: String)
    /// Called when a guest reaches a healthy state (heartbeat). Clears the watchdog.
    func noteHealthy(bundleID: String)
}
