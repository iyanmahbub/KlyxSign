//
//  SafeModeGuard.swift
//  KlyxSign
//
//  Launch bookkeeping for guest apps, and the switch that disables tweak injection.
//
//  THE PROBLEM
//  -----------
//  A tweak that crashes a guest app on launch makes KlyxSign unusable: every attempt
//  to start that app dies in the same place, and the user cannot reach the toggle that
//  would disable the tweak because the app never survives long enough to show it.
//
//  WHAT THIS DOES, AND WHAT IT HONESTLY CANNOT DO
//  ----------------------------------------------
//  The crash happens in *another process* (the guest), so this cannot observe it
//  directly. Two mechanisms actually exist and are used:
//
//    1. A pre-launch record. `noteLaunch` writes "guest X started at T" to the shared
//       suite. If KlyxSign is started again and the record for X is still unacknowledged
//       and recent, the previous session did not reach a healthy state -> Safe Mode.
//       `noteHealthy` clears the record. Today the heartbeat is posted by KlyxSign
//       itself once the guest hand-off returns, which covers "the hand-off threw" and
//       "KlyxSign died while launching", but NOT "the guest launched and then crashed
//       on its own". Closing that gap needs a probe in the guest process; the vendored
//       substrate has no such hook, so it is stated here rather than papered over.
//
//    2. The user switch. "Bypass tweaks for the next launch" is always available, and
//       is what the banner offers. This one always works.
//
//  The lever is real: `GuestAppInfo.dontLoadTweakLoader` / `dontInjectTweakLoader` are
//  persisted to the guest's `GuestAppInfo.plist` and read by `LCBootstrap.m` at launch
//  (lines 653-701) to decide whether to dlopen `TweakLoader.dylib` and patch the
//  executable. Both are set here; they are restored when Safe Mode is switched off.
//

import Foundation
import KlyxShared

@MainActor
final class SafeModeGuard: ObservableObject, SafeModePort {

    static let shared = SafeModeGuard()

    /// App-group suite: shared with the Live Activity and the engines.
    private let defaults: UserDefaults
    /// Standard suite: the fallback `KlyxGuestLoader.m` uses when the group is missing.
    private let fallback: UserDefaults

    private enum Key {
        static let active = "KlyxSafeModeActive"
        static let faultingName = "KlyxSafeModeGuestName"
        static let faultingBundleID = "KlyxSafeModeGuestBundleID"
        /// Every guest whose tweak loading was switched off by Safe Mode. More than
        /// one guest can fault before the user comes back, so restoring must visit
        /// all of them, not just the last.
        static let disabledGuests = "KlyxSafeModeDisabledGuests"
        static let bannerDismissed = "KlyxSafeModeBannerDismissed"
        static let pending = "KlyxSafeModePendingLaunch"
        static let pendingAt = "KlyxSafeModePendingLaunchAt"
        /// A launch record older than this is treated as stale rather than crashed:
        /// the user may simply have force-quit a working app days ago.
        static let staleness: TimeInterval = 12 * 60 * 60
    }

    @Published private(set) var isActive: Bool
    @Published private(set) var faultingGuestName: String?
    /// Banner visibility is its own switch: "Keep off" must be able to hide the
    /// banner while leaving tweak injection disabled.
    @Published private(set) var isBannerVisible: Bool

    private init() {
        let suite = UserDefaults(suiteName: Klyx.appGroupID) ?? .standard
        defaults = suite
        fallback = .standard
        // Locals, then assignments: `read` is an instance method and cannot run
        // before every stored property is initialised.
        let active = suite.bool(forKey: Key.active)
        let name = suite.string(forKey: Key.faultingName) ?? UserDefaults.standard.string(forKey: Key.faultingName)
        let dismissed = (suite.object(forKey: Key.bannerDismissed) as? Bool)
            ?? (UserDefaults.standard.object(forKey: Key.bannerDismissed) as? Bool)
            ?? false
        isActive = active
        faultingGuestName = name
        isBannerVisible = active && !dismissed
    }

    // MARK: - Launch bookkeeping (SafeModePort)

    func noteLaunch(bundleID: String, guestName: String) {
        write(guestName, Key.faultingName)
        write(bundleID, Key.faultingBundleID)
        write(bundleID, Key.pending)
        write(Date().timeIntervalSince1970, Key.pendingAt)
    }

    func noteHealthy(bundleID: String) {
        // `read` is generic; binding the result to a local first keeps the type
        // inference local to this line instead of reaching into the comparison below.
        let pending = read(Key.pending) as String?
        guard pending == bundleID else { return }
        remove(Key.pending)
        remove(Key.pendingAt)
    }

    // MARK: - Startup evaluation

    /// Call once at launch, before the first container screen is built.
    ///
    /// Escalates to Safe Mode when the last recorded launch never reported healthy
    /// and is recent enough to be the same incident. `autoGuard` is the persisted
    /// Safe Mode Guard rule from IPA & Signing Rules; when it is off, the record is
    /// still consumed (so it cannot escalate later once the rule goes back on) but
    /// Safe Mode never arms by itself — the user's manual toggle still works.
    func evaluateAtStartup(autoGuard: Bool = true) {
        guard let pending: String = read(Key.pending) else { return }
        let startedAt: Double = read(Key.pendingAt) ?? 0
        let decision = Self.startupDecision(pendingBundleID: pending,
                                            startedAt: startedAt,
                                            now: Date().timeIntervalSince1970,
                                            alreadyActive: isActive)
        // The record is consumed either way: a stale one is noise, not evidence, and
        // leaving it behind would make it escalate on a later launch once it is only
        // *more* stale.
        remove(Key.pending)
        remove(Key.pendingAt)

        if autoGuard, case .escalate(let bundleID) = decision {
            activate(for: bundleID)
        }
    }

    /// What a launch record means, with no storage and no clock of its own.
    ///
    /// Split out of `evaluateAtStartup` because the escalation policy is the part that
    /// can be wrong, and it was untestable while it read `UserDefaults` and `Date()`.
    static func startupDecision(pendingBundleID: String,
                                startedAt: Double,
                                now: Double,
                                alreadyActive: Bool) -> StartupDecision {
        // A record stamped in the future cannot come from a real earlier launch:
        // either the clock moved or the record is corrupt. Neither is evidence.
        let age = now - startedAt
        guard age >= 0 else { return .ignoreCorruptRecord }
        guard age < Key.staleness else { return .ignoreStaleRecord }
        // A user who already chose Safe Mode must not be second-guessed.
        guard !alreadyActive else { return .ignoreAlreadyActive }
        return .escalate(bundleID: pendingBundleID)
    }

    /// Outcome of reading the launch record at startup.
    enum StartupDecision: Equatable {
        /// The last launch never reported healthy: enter Safe Mode for this guest.
        case escalate(bundleID: String)
        /// Older than the staleness window; treated as a force-quit, not a crash.
        case ignoreStaleRecord
        /// Negative age: clock change or corrupt record.
        case ignoreCorruptRecord
        /// Safe Mode is already on; keep the user's choice.
        case ignoreAlreadyActive
    }

    // MARK: - User control

    func setActive(_ active: Bool) {
        if active {
            activate(for: read(Key.faultingBundleID) as String?)
        } else {
            deactivate()
        }
    }

    /// Hides the banner without touching the tweak-injection switch: the user keeps
    /// Safe Mode's protection and stops being nagged by a banner they understood.
    func dismissBanner() {
        isBannerVisible = false
        write(true, Key.bannerDismissed)
    }

    /// Turns Safe Mode on and bypasses tweak loading for the guest that faulted.
    func activate(for bundleID: String?) {
        write(true, Key.active)
        isActive = true
        // A new incident re-shows the banner, even if an earlier one was dismissed.
        remove(Key.bannerDismissed)
        isBannerVisible = true
        if let bundleID {
            applySafeModeToGuest(bundleID, enabled: true)
            var disabled: [String] = read(Key.disabledGuests) ?? []
            if !disabled.contains(bundleID) {
                disabled.append(bundleID)
                write(disabled, Key.disabledGuests)
            }
        }
    }

    private func deactivate() {
        write(false, Key.active)
        isActive = false
        isBannerVisible = false

        // Restore tweak loading for every guest Safe Mode switched off (there can
        // be more than one if several faulted before the user returned), so
        // switching Safe Mode off is not a one-way door.
        let disabled: [String] = (read(Key.disabledGuests) ?? []) as [String]
        let legacy: String? = read(Key.faultingBundleID)
        var all = disabled
        if let legacy, !all.contains(legacy) { all.append(legacy) }
        for bundleID in all {
            applySafeModeToGuest(bundleID, enabled: false)
        }
        remove(Key.disabledGuests)
        remove(Key.faultingBundleID)
        remove(Key.faultingName)
        remove(Key.bannerDismissed)
        faultingGuestName = nil
    }

    // MARK: - The engine lever
    //
    // Both flags are real `GuestAppInfo` properties (GuestAppInfo.h:33-34). Setting them and
    // calling `-save` rewrites the guest's GuestAppInfo.plist, which `LCBootstrap.m` reads
    // on the next launch.
    private func applySafeModeToGuest(_ bundleID: String, enabled: Bool) {
        var patched = 0

        // 1. The live objects. `runApp` launches from `GuestRuntimeStore`, which holds its own
        //    `GuestAppInfo`; patching a second instance read back from disk would leave the
        //    in-memory copy stale and the next launch would still inject tweaks.
        let live = GuestRuntimeStore.shared.allApps
            .filter { $0.bundleIdentifier() == bundleID || $0.relativeBundlePath == bundleID }

        // 2. Only when the model has not loaded this guest yet (early startup, before the
        //    list is built) fall back to the on-disk copies. `GuestStore` sets
        //    `relativeBundlePath`, which the earlier version of this method did not, so
        //    matching by path never worked here.
        let disk = live.isEmpty ? GuestStore.guests(matching: bundleID) : []
        if live.isEmpty && disk.isEmpty {
            NSLog("[KlyxSign] Safe Mode: no guest matches %@; nothing to patch.", bundleID)
            return
        }

        for info in live + disk {
            info.dontLoadTweakLoader = enabled
            info.dontInjectTweakLoader = enabled
            info.save()          // rewrites GuestAppInfo.plist, which LCBootstrap reads
            patched += 1
        }
        NSLog("[KlyxSign] Safe Mode: tweak injection %@ for %d copy/copies of %@",
              enabled ? "disabled" : "enabled", patched, bundleID)
    }

    // MARK: - Dual-suite read/write
    //
    // Mirrored for the same reason CertificateSyncService mirrors: KlyxGuestLoader.m falls back
    // to standard defaults when the app group is unavailable, and a missing group must
    // not make Safe Mode silently ineffective.

    private func write(_ value: Any, _ key: String) {
        defaults.set(value, forKey: key)
        fallback.set(value, forKey: key)
    }

    private func read<T>(_ key: String) -> T? {
        (defaults.object(forKey: key) as? T) ?? (fallback.object(forKey: key) as? T)
    }

    private func remove(_ key: String) {
        defaults.removeObject(forKey: key)
        fallback.removeObject(forKey: key)
    }
}
