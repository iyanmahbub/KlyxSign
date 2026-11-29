//
//  AppearancePreferencesService.swift
//  KlyxSign/Services
//
//  `AppearancePort` adapter. Persists `KlyxAppearancePreferences` as JSON in
//  Application Support/KlyxSign/appearance.json. Writes are atomic; a corrupt
//  file falls back to defaults rather than trapping the tab bar.
//

import Foundation
import KlyxShared

@MainActor
final class AppearancePreferencesService: AppearancePort {

    var preferences: KlyxAppearancePreferences
    var onChange: (() -> Void)?

    private let fileURL: URL

    init(fileURL: URL = KlyxPaths.support.appendingPathComponent("appearance.json")) {
        self.fileURL = fileURL
        self.preferences = Self.load(from: fileURL) ?? .default
    }

    func update(_ newValue: KlyxAppearancePreferences) {
        preferences = newValue.validated()
        persist()
        onChange?()
    }

    func resetToDefaults() {
        update(.default)
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(preferences)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            assertionFailure("AppearancePreferencesService persist failed: \(error)")
        }
    }

    nonisolated private static func load(from url: URL) -> KlyxAppearancePreferences? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(KlyxAppearancePreferences.self, from: data))
            .map { $0.validated() }
    }
}
