//
//  AppearancePreferencesService.swift
//  VexSign/Services
//
//  `AppearancePort` adapter. Persists `VexAppearancePreferences` as JSON in
//  Application Support/VexSign/appearance.json. Writes are atomic; a corrupt
//  file falls back to defaults rather than trapping the tab bar.
//

import Foundation
import VexShared

@MainActor
final class AppearancePreferencesService: AppearancePort {

    var preferences: VexAppearancePreferences
    var onChange: (() -> Void)?

    private let fileURL: URL

    init(fileURL: URL = VexPaths.support.appendingPathComponent("appearance.json")) {
        self.fileURL = fileURL
        self.preferences = Self.load(from: fileURL) ?? .default
    }

    func update(_ newValue: VexAppearancePreferences) {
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

    nonisolated private static func load(from url: URL) -> VexAppearancePreferences? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONDecoder().decode(VexAppearancePreferences.self, from: data))
            .map { $0.validated() }
    }
}
