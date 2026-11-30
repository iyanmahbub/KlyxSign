//
//  SigningRulesService.swift
//  KlyxSign/Services
//
//  `SigningRulesPort` adapter. Same persistence discipline as the appearance
//  store: JSON in Application Support/KlyxSign, atomic writes, corrupt files
//  fall back to `KlyxSigningRules.default` instead of failing at launch.
//

import Foundation
import KlyxShared

@MainActor
final class SigningRulesService: SigningRulesPort {

    var rules: KlyxSigningRules
    var onChange: (() -> Void)?

    private let fileURL: URL

    init(fileURL: URL = KlyxPaths.support.appendingPathComponent("signing-rules.json")) {
        self.fileURL = fileURL
        self.rules = Self.load(from: fileURL) ?? .default
    }

    func update(_ newValue: KlyxSigningRules) {
        rules = newValue
        persist()
        onChange?()
    }

    func resetToDefaults() {
        update(.default)
    }

    private func persist() {
        do {
            let data = try JSONEncoder().encode(rules)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            assertionFailure("SigningRulesService persist failed: \(error)")
        }
    }

    nonisolated private static func load(from url: URL) -> KlyxSigningRules? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(KlyxSigningRules.self, from: data)
    }
}
