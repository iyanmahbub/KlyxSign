//
//  SigningRulesService.swift
//  VexSign/Services
//
//  `SigningRulesPort` adapter. Same persistence discipline as the appearance
//  store: JSON in Application Support/VexSign, atomic writes, corrupt files
//  fall back to `VexSigningRules.default` instead of failing at launch.
//

import Foundation
import VexShared

@MainActor
final class SigningRulesService: SigningRulesPort {

    var rules: VexSigningRules
    var onChange: (() -> Void)?

    private let fileURL: URL

    init(fileURL: URL = VexPaths.support.appendingPathComponent("signing-rules.json")) {
        self.fileURL = fileURL
        self.rules = Self.load(from: fileURL) ?? .default
    }

    func update(_ newValue: VexSigningRules) {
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

    nonisolated private static func load(from url: URL) -> VexSigningRules? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(VexSigningRules.self, from: data)
    }
}
