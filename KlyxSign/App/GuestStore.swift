//
//  GuestStore.swift
//  KlyxSign
//
//  Enumerates guest `.app` bundles across both private (`Documents/Applications`)
//  and shared (`LiveContainer/Applications`) container directories without requiring
//  the UI store to have already scanned disk.
//

import Foundation

enum GuestStore {

    /// Both guest `Applications/` directories (private first, shared second).
    static var roots: [URL] {
        var result: [URL] = [GuestContainerPaths.bundlePath]
        let shared = GuestContainerPaths.sharedBundlePath
        if shared.standardizedFileURL != GuestContainerPaths.bundlePath.standardizedFileURL {
            result.append(shared)
        }
        return result
    }

    /// Loads `GuestAppInfo` for every `.app` currently on disk across both roots.
    static func allGuests() -> [GuestAppInfo] {
        let fm = FileManager.default
        var found: [GuestAppInfo] = []
        let privateRoot = GuestContainerPaths.bundlePath.standardizedFileURL

        for root in roots {
            guard let items = try? fm.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            let isSharedRoot = root.standardizedFileURL != privateRoot
            for item in items where item.pathExtension.lowercased() == "app" {
                if let info = GuestAppInfo(bundlePath: item.path, isShared: isSharedRoot) {
                    found.append(info)
                }
            }
        }
        return found
    }

    /// Every guest matching `bundleID` across private and shared container roots.
    static func guests(matching bundleID: String) -> [GuestAppInfo] {
        allGuests().filter { $0.bundleIdentifier() == bundleID }
    }
}
