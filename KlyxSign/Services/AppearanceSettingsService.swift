//
//  AppearanceSettingsService.swift
//  KlyxSign/Services
//
//  Main-actor port adapter with serialized, atomic JSON persistence isolated in a
//  dedicated actor. Invalid preferences are quarantined instead of blocking launch.
//

import Combine
import Foundation
import KlyxShared

@MainActor
final class AppearanceSettingsService: ObservableObject, AppearancePort {
    @Published private(set) var settings = AppearanceSettings()
    var onChange: (() -> Void)?

    private let store: AppearanceSettingsStore
    private var revision: UInt64 = 0
    private var hasUserChanges = false

    init(fileURL: URL = KlyxPaths.support.appendingPathComponent("appearance.json")) {
        let settingsStore = AppearanceSettingsStore(fileURL: fileURL)
        store = settingsStore
        Task { [weak self, settingsStore] in
            let saved = await settingsStore.load()
            guard let self, !self.hasUserChanges else { return }
            self.settings = saved
            self.onChange?()
        }
    }

    func setTheme(_ theme: KlyxTheme) {
        var next = settings
        next.theme = theme
        commit(next)
    }

    func setAccent(_ accent: KlyxAccentPreset) {
        var next = settings
        next.accent = accent
        commit(next)
    }

    func setHapticsEnabled(_ enabled: Bool) {
        var next = settings
        next.hapticsEnabled = enabled
        commit(next)
    }

    private func commit(_ next: AppearanceSettings) {
        guard next != settings else { return }
        settings = next
        hasUserChanges = true
        revision &+= 1
        let writeRevision = revision
        let store = store
        Task { await store.save(next, revision: writeRevision) }
        onChange?()
    }
}

private actor AppearanceSettingsStore {
    private let fileURL: URL
    private var latestRevision: UInt64 = 0

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    func load() -> AppearanceSettings {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return AppearanceSettings()
        }
        do {
            let data = try Data(contentsOf: fileURL)
            return try JSONDecoder().decode(AppearanceSettings.self, from: data)
        } catch {
            quarantineUnreadableFile()
            return AppearanceSettings()
        }
    }

    func save(_ settings: AppearanceSettings, revision: UInt64) {
        guard revision >= latestRevision else { return }
        do {
            let data = try JSONEncoder().encode(settings)
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try data.write(to: fileURL, options: .atomic)
            latestRevision = revision
        } catch {
            // A transient disk-full/permission error must not interrupt the current
            // session. The last good preferences remain on disk.
        }
    }

    private func quarantineUnreadableFile() {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fileURL.path) else { return }
        var quarantine = fileURL.appendingPathExtension("corrupt")
        if fileManager.fileExists(atPath: quarantine.path) {
            quarantine = fileURL.appendingPathExtension("corrupt-\(UUID().uuidString)")
        }
        try? fileManager.moveItem(at: fileURL, to: quarantine)
    }
}
