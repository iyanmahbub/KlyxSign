//
//  GuestStore.swift
//  KlyxSign/App
//
//  Walking guest directories and resolving one guest's `LCAppInfo`.
//
//  WHY THIS IS A SHARED HELPER AND NOT TWO COPIES
//  ----------------------------------------------
//  It was two copies, and both were subtly wrong in the same way:
//
//    1. `KlyxBootstrap.loadContainerApps` and `SafeModeGuard.onDiskGuests` each walked
//       the two guest roots, but only the bootstrap set `relativeBundlePath` on the
//       freshly constructed `LCAppInfo`. The guard's copies therefore had a nil
//       `relativeBundlePath`, so matching a faulting guest by path silently missed and
//       the tweak bypass never applied.
//
//    2. `LCAppInfo(bundlePath:)` is `instancetype`, not nullable, and there is no
//       nullability audit region in `LCAppInfo.h`. That makes the initialiser
//       *implicitly unwrapped* in Swift, so `guard let info = LCAppInfo(…)` is a
//       compile error: the expression is non-optional. The vendored bootstrap calls it
//       with `!`, which is the only thing the imported signature allows.
//
//  Guests live at `Documents/Applications/<uuid>.app`, so the directory name is not the
//  bundle id. Identity comes from the plist inside; the path is recorded alongside it.
//

import Foundation

enum GuestStore {

    /// The roots a guest can live under: this app's documents, and the app group's
    /// LiveContainer directory (see `LCPath`).
    ///
    /// Deduplicated on the resolved path. When the app group is unavailable `LCPath`
    /// falls back to the app's own documents directory, so both roots become the same
    /// folder; walking it twice used to mean every guest was listed twice.
    static var roots: [(url: URL, isShared: Bool)] {
        var seen: Set<String> = []
        var unique: [(URL, Bool)] = []
        for candidate in [(LCPath.bundlePath, false), (LCPath.lcGroupBundlePath, true)] {
            let path = candidate.0.standardizedFileURL.path
            if seen.insert(path).inserted {
                unique.append(candidate)
            }
        }
        return unique
    }

    /// Every guest bundle on disk, with `relativeBundlePath` populated.
    ///
    /// `LCAppInfo` eagerly reads the guest's `Info.plist` in its initialiser, so a
    /// directory that is not a valid guest yields a half-built object. Those are skipped
    /// by requiring a bundle identifier, which is what every caller here needs anyway.
    static func allGuests(configure: (LCAppInfo, Bool) -> Void = { _, _ in }) -> [LCAppInfo] {
        let fm = FileManager.default
        var found: [LCAppInfo] = []

        for root in roots {
            let names = (try? fm.contentsOfDirectory(atPath: root.url.path)) ?? []
            for name in names where name.hasSuffix(".app") {
                let url = root.url.appendingPathComponent(name)
                guard let info = LCAppInfo(bundlePath: url.path) else { continue }
                info.relativeBundlePath = name
                info.isShared = root.isShared
                guard let bundleID = info.bundleIdentifier(), !bundleID.isEmpty else { continue }
                configure(info, root.isShared)
                found.append(info)
            }
        }
        return found
    }

    /// The guest a recorded identifier refers to. Matches on bundle identifier or on the
    /// relative bundle path, because a launch can be recorded either way.
    static func guests(matching identifier: String) -> [LCAppInfo] {
        allGuests().filter {
            $0.bundleIdentifier() == identifier || $0.relativeBundlePath == identifier
        }
    }
}
