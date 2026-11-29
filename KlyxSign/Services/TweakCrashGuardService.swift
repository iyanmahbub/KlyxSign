//
//  TweakCrashGuardService.swift
//  KlyxSign/Services
//
//  `TweakCrashGuardPort` adapter implementing per-app rapid-crash loop tracking
//  (`consecutiveRapidCrashCount`) and Tweak Safe-Mode (`tweakSafeModeEnabled`).
//
//  When a guest or signed app with injected `.dylib` / `.deb` tweaks terminates
//  within 5 seconds of launch twice in a row, it automatically sets
//  `tweakSafeModeEnabled = true` and exposes the prompt state so the user can choose
//  "Safe Mode Available — Launch Without Tweaks" (skipping tweak injection for that
//  launch while keeping tweaks configured so individual `.dylib`s can be toggled off).
//

import Foundation
import KlyxShared

@MainActor
final class TweakCrashGuardService: TweakCrashGuardPort, ObservableObject {

    static let shared = TweakCrashGuardService()
    static let storageKey = "klyx.tweakCrashGuard.records.v1"

    var onChange: (() -> Void)?

    private let defaults: UserDefaults
    private let fallbackDefaults: UserDefaults
    private var records: [String: TweakCrashGuardRecord] = [:]

    init(defaults: UserDefaults? = nil,
         fallbackDefaults: UserDefaults = .standard) {
        let resolvedPrimary = defaults ?? UserDefaults(suiteName: Klyx.appGroupID) ?? .standard
        self.defaults = resolvedPrimary
        self.fallbackDefaults = fallbackDefaults
        self.records = Self.loadRecords(primary: resolvedPrimary, fallback: fallbackDefaults)
    }

    // MARK: - Queries

    func record(for appIdentifier: String) -> TweakCrashGuardRecord? {
        if let direct = records[appIdentifier] {
            return direct
        }
        return records.values.first {
            $0.bundleID.caseInsensitiveCompare(appIdentifier) == .orderedSame
        }
    }

    func flaggedRecords() -> [TweakCrashGuardRecord] {
        records.values
            .filter(\.tweakSafeModeEnabled)
            .sorted { ($0.lastCrashAt ?? .distantPast) > ($1.lastCrashAt ?? .distantPast) }
    }

    // MARK: - Lifecycle Recording

    func noteLaunchStarted(appIdentifier: String,
                           bundleID: String,
                           displayName: String,
                           hasInjectedTweaks: Bool,
                           at date: Date = Date()) {
        let key = resolvedKey(for: appIdentifier)
        var current = records[key] ?? TweakCrashGuardRecord(
            appIdentifier: appIdentifier,
            bundleID: bundleID,
            displayName: displayName.isEmpty ? bundleID : displayName,
            hasInjectedTweaks: hasInjectedTweaks
        )
        current.bundleID = bundleID
        if !displayName.isEmpty {
            current.displayName = displayName
        }
        current.hasInjectedTweaks = hasInjectedTweaks
        current.activeLaunchStartedAt = hasInjectedTweaks ? date : nil
        records[key] = current
        persist()
        notifyChange()
    }

    @discardableResult
    func noteProcessTerminated(appIdentifier: String,
                               at date: Date = Date()) -> TweakCrashGuardRecord? {
        let key = resolvedKey(for: appIdentifier)
        guard var current = records[key] else { return nil }
        let evaluated = Self.evaluateTermination(record: current, terminatedAt: date)
        current = evaluated
        records[key] = current
        persist()
        notifyChange()
        return current
    }

    func noteLaunchSurvivedThreshold(appIdentifier: String) {
        let key = resolvedKey(for: appIdentifier)
        guard var current = records[key] else { return }
        current.activeLaunchStartedAt = nil
        current.consecutiveRapidCrashCount = 0
        current.tweakSafeModeEnabled = false
        records[key] = current
        persist()
        notifyChange()
    }

    func armSafeLaunchWithoutTweaks(for appIdentifier: String) {
        let key = resolvedKey(for: appIdentifier)
        if var current = records[key] {
            current.skipTweaksForNextLaunch = true
            current.activeLaunchStartedAt = nil
            records[key] = current
        } else {
            records[key] = TweakCrashGuardRecord(
                appIdentifier: appIdentifier,
                bundleID: appIdentifier,
                displayName: appIdentifier,
                hasInjectedTweaks: false,
                tweakSafeModeEnabled: true,
                consecutiveRapidCrashCount: TweakCrashGuardRecord.crashLoopThreshold,
                activeLaunchStartedAt: nil,
                skipTweaksForNextLaunch: true,
                lastCrashAt: nil
            )
        }
        persist()
        notifyChange()
    }

    func consumeSafeLaunchBypass(for appIdentifier: String) -> Bool {
        let key = resolvedKey(for: appIdentifier)
        guard var current = records[key], current.skipTweaksForNextLaunch else {
            return false
        }
        current.skipTweaksForNextLaunch = false
        current.activeLaunchStartedAt = nil
        records[key] = current
        persist()
        notifyChange()
        return true
    }

    func setTweakSafeModeEnabled(_ enabled: Bool, for appIdentifier: String) {
        let key = resolvedKey(for: appIdentifier)
        if var current = records[key] {
            current.tweakSafeModeEnabled = enabled
            if !enabled {
                current.consecutiveRapidCrashCount = 0
                current.skipTweaksForNextLaunch = false
                current.activeLaunchStartedAt = nil
            }
            records[key] = current
        } else if enabled {
            records[key] = TweakCrashGuardRecord(
                appIdentifier: appIdentifier,
                bundleID: appIdentifier,
                displayName: appIdentifier,
                hasInjectedTweaks: true,
                tweakSafeModeEnabled: true,
                consecutiveRapidCrashCount: 0
            )
        }
        persist()
        notifyChange()
    }

    func clearCrashLoop(for appIdentifier: String) {
        let key = resolvedKey(for: appIdentifier)
        guard var current = records[key] else { return }
        current.tweakSafeModeEnabled = false
        current.consecutiveRapidCrashCount = 0
        current.skipTweaksForNextLaunch = false
        current.activeLaunchStartedAt = nil
        records[key] = current
        persist()
        notifyChange()
    }

    /// Reconciles an unacknowledged rapid termination when KlyxSign restarts after a
    /// guest launch killed or exited the host process.
    @discardableResult
    func reconcilePendingLaunchAtStartup(now: Date = Date()) -> [TweakCrashGuardRecord] {
        var escalated: [TweakCrashGuardRecord] = []
        var mutated = false

        for (key, existing) in records {
            guard let startedAt = existing.activeLaunchStartedAt else { continue }
            let elapsed = now.timeIntervalSince(startedAt)
            if elapsed >= 0 && elapsed <= TweakCrashGuardRecord.rapidCrashWindowSeconds {
                let updated = Self.evaluateTermination(record: existing, terminatedAt: now)
                records[key] = updated
                mutated = true
                if updated.tweakSafeModeEnabled {
                    escalated.append(updated)
                }
            } else {
                var cleared = existing
                cleared.activeLaunchStartedAt = nil
                if elapsed > TweakCrashGuardRecord.rapidCrashWindowSeconds {
                    cleared.consecutiveRapidCrashCount = 0
                }
                records[key] = cleared
                mutated = true
            }
        }

        if mutated {
            persist()
            notifyChange()
        }
        return escalated
    }

    // MARK: - Pure Crash-Window Policy

    nonisolated static func evaluateTermination(record: TweakCrashGuardRecord,
                                                terminatedAt: Date) -> TweakCrashGuardRecord {
        var updated = record
        guard let startedAt = record.activeLaunchStartedAt else {
            return updated
        }
        updated.activeLaunchStartedAt = nil

        guard record.hasInjectedTweaks else {
            updated.consecutiveRapidCrashCount = 0
            return updated
        }

        let runtimeSeconds = terminatedAt.timeIntervalSince(startedAt)
        guard runtimeSeconds >= 0 else {
            // Clock skew: ignore without incrementing crash streak.
            return updated
        }

        if runtimeSeconds <= TweakCrashGuardRecord.rapidCrashWindowSeconds {
            updated.consecutiveRapidCrashCount += 1
            updated.lastCrashAt = terminatedAt
            if updated.consecutiveRapidCrashCount >= TweakCrashGuardRecord.crashLoopThreshold {
                updated.tweakSafeModeEnabled = true
            }
        } else {
            updated.consecutiveRapidCrashCount = 0
            updated.tweakSafeModeEnabled = false
        }
        return updated
    }

    // MARK: - Persistence

    private func resolvedKey(for identifier: String) -> String {
        if records[identifier] != nil {
            return identifier
        }
        if let match = records.first(where: {
            $0.value.bundleID.caseInsensitiveCompare(identifier) == .orderedSame
        }) {
            return match.key
        }
        return identifier
    }

    private func persist() {
        guard let encoded = try? JSONEncoder().encode(records) else { return }
        defaults.set(encoded, forKey: Self.storageKey)
        if defaults !== fallbackDefaults {
            fallbackDefaults.set(encoded, forKey: Self.storageKey)
        }
    }

    private static func loadRecords(primary: UserDefaults,
                                    fallback: UserDefaults) -> [String: TweakCrashGuardRecord] {
        let data = primary.data(forKey: storageKey) ?? fallback.data(forKey: storageKey)
        guard let data,
              let decoded = try? JSONDecoder().decode([String: TweakCrashGuardRecord].self, from: data) else {
            return [:]
        }
        return decoded
    }

    private func notifyChange() {
        objectWillChange.send()
        onChange?()
    }
}
