//
//  KlyxThemeStyle.swift
//  KlyxDesignSystem
//
//  Seven named, distinct appearance palettes and six independent accent presets.
//  The shared package owns stable names and swatches; rendering stays in SwiftUI here.
//

import KlyxShared
import SwiftUI

public struct KlyxThemePalette {
    public let background: Color
    public let surface: Color
    public let primaryText: Color
    public let secondaryText: Color
    public let accent: Color
    public let isDark: Bool

    public init(background: Color,
                surface: Color,
                primaryText: Color,
                secondaryText: Color,
                accent: Color,
                isDark: Bool) {
        self.background = background
        self.surface = surface
        self.primaryText = primaryText
        self.secondaryText = secondaryText
        self.accent = accent
        self.isDark = isDark
    }
}

public enum KlyxThemeStyle {
    public static func preferredColorScheme(for theme: KlyxTheme) -> ColorScheme? {
        switch theme {
        case .system: return nil
        case .paper, .luna: return .light
        case .midnightViolet, .graphite, .oledBlack, .flare: return .dark
        }
    }

    public static func accentColor(for accent: KlyxAccentPreset) -> Color {
        Color(hex: accent.hex)
    }

    public static func swatchColor(for theme: KlyxTheme) -> Color {
        Color(hex: theme.swatchHex)
    }

    public static func palette(for theme: KlyxTheme,
                               accent: KlyxAccentPreset,
                               systemColorScheme: ColorScheme) -> KlyxThemePalette {
        let isDark: Bool
        switch theme {
        case .system:
            isDark = systemColorScheme == .dark
        case .paper, .luna:
            isDark = false
        case .midnightViolet, .graphite, .oledBlack, .flare:
            isDark = true
        }

        let background: Color
        let surface: Color
        switch theme {
        case .system:
            background = isDark ? Color(red: 0.055, green: 0.055, blue: 0.065)
                                : Color(red: 0.98, green: 0.98, blue: 0.99)
            surface = isDark ? Color(red: 0.105, green: 0.105, blue: 0.12)
                             : Color.white
        case .midnightViolet:
            background = Color(red: 0.045, green: 0.025, blue: 0.085)
            surface = Color(red: 0.105, green: 0.065, blue: 0.17)
        case .graphite:
            background = Color(red: 0.075, green: 0.08, blue: 0.095)
            surface = Color(red: 0.14, green: 0.15, blue: 0.17)
        case .paper:
            background = Color(red: 0.965, green: 0.945, blue: 0.90)
            surface = Color(red: 0.995, green: 0.985, blue: 0.95)
        case .oledBlack:
            background = .black
            surface = Color(red: 0.055, green: 0.055, blue: 0.06)
        case .luna:
            background = Color(red: 0.925, green: 0.91, blue: 0.99)
            surface = Color(red: 0.98, green: 0.97, blue: 1.0)
        case .flare:
            background = Color(red: 0.09, green: 0.045, blue: 0.025)
            surface = Color(red: 0.16, green: 0.085, blue: 0.045)
        }

        return KlyxThemePalette(
            background: background,
            surface: surface,
            primaryText: isDark ? Color.white : Color(red: 0.10, green: 0.10, blue: 0.12),
            secondaryText: isDark ? Color.white.opacity(0.72) : Color(red: 0.34, green: 0.34, blue: 0.38),
            accent: accentColor(for: accent),
            isDark: isDark
        )
    }
}

private extension Color {
    init(hex: String) {
        let raw = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: raw).scanHexInt64(&value)
        let red = Double((value >> 16) & 0xFF) / 255
        let green = Double((value >> 8) & 0xFF) / 255
        let blue = Double(value & 0xFF) / 255
        self.init(red: red, green: green, blue: blue)
    }
}
