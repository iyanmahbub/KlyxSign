//
//  Theme.swift
//  KlyxDesignSystem
//
//  The seven curated KlyxSign appearances plus the eight accent presets.
//  Pure SwiftUI value types — the palette is computed, never persisted;
//  persistence (which theme the user picked) lives behind `AppearancePort`.
//
//  SwiftUI ↛ KlyxShared only; no services, no engines.
//

import KlyxShared
import SwiftUI

// MARK: - Hex color

public extension Color {
    /// `#RRGGBB` (case-insensitive). Unknown input falls back to clear rather than crashing.
    init(hex: String) {
        var raw = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.hasPrefix("#") { raw.removeFirst() }
        guard raw.count == 6, let value = UInt64(raw, radix: 16) else {
            self = .clear
            return
        }
        self = Color(red: Double((value >> 16) & 0xFF) / 255.0,
                     green: Double((value >> 8) & 0xFF) / 255.0,
                     blue: Double(value & 0xFF) / 255.0)
    }
}

public extension KlyxAccentPreset {
    var color: Color { Color(hex: hex) }
}

// MARK: - Palette

/// Resolved colors for one theme. Views read this value; they never branch on the
/// theme enum themselves, which keeps every screen visually consistent.
public struct KlyxThemePalette: Sendable, Equatable {
    public let id: KlyxThemeID
    /// `nil` means "follow the OS".
    public let colorScheme: ColorScheme?
    public let background: Color
    public let surface: Color
    public let surfaceRaised: Color
    public let border: Color
    /// Rubbed diagonal sheen used on hero artwork and the brand identity card.
    public let sheen: [Color]
    public let isDark: Bool

    public init(id: KlyxThemeID,
                colorScheme: ColorScheme?,
                background: Color,
                surface: Color,
                surfaceRaised: Color,
                border: Color,
                sheen: [Color],
                isDark: Bool) {
        self.id = id
        self.colorScheme = colorScheme
        self.background = background
        self.surface = surface
        self.surfaceRaised = surfaceRaised
        self.border = border
        self.sheen = sheen
        self.isDark = isDark
    }
}

#if canImport(UIKit)
private let adaptiveBackground = Color(.systemBackground)
private let adaptiveGrouped = Color(.secondarySystemGroupedBackground)
private let adaptiveTertiary = Color(.tertiarySystemGroupedBackground)
#else
private let adaptiveBackground = Color(white: 1.0)
private let adaptiveGrouped = Color(white: 0.95)
private let adaptiveTertiary = Color(white: 0.90)
#endif

public enum KlyxThemes {

    /// The single source of truth for the seven curated looks. Swatch order is stable.
    public static let all: [KlyxThemeID] = [.system, .midnightViolet, .graphite, .paper, .oledBlack, .luna, .flare]

    public static func palette(for id: KlyxThemeID) -> KlyxThemePalette {
        switch id {
        case .system:
            return KlyxThemePalette(
                id: id,
                colorScheme: nil,
                background: adaptiveBackground,
                surface: adaptiveGrouped,
                surfaceRaised: adaptiveTertiary,
                border: Color.primary.opacity(0.10),
                sheen: [Color.primary.opacity(0.16), Color.primary.opacity(0.04)],
                isDark: false)
        case .midnightViolet:
            return KlyxThemePalette(
                id: id,
                colorScheme: .dark,
                background: Color(hex: "#14101F"),
                surface: Color(hex: "#1E1830"),
                surfaceRaised: Color(hex: "#27203D"),
                border: Color(hex: "#6D5BA8").opacity(0.42),
                sheen: [Color(hex: "#A78BFA").opacity(0.5), Color(hex: "#F43F5E").opacity(0.28)],
                isDark: true)
        case .graphite:
            return KlyxThemePalette(
                id: id,
                colorScheme: .dark,
                background: Color(hex: "#161719"),
                surface: Color(hex: "#1F2023"),
                surfaceRaised: Color(hex: "#28292D"),
                border: Color(hex: "#8E8E93").opacity(0.30),
                sheen: [Color(hex: "#A8A8AD").opacity(0.4), Color(hex: "#3A3A3C").opacity(0.4)],
                isDark: true)
        case .paper:
            return KlyxThemePalette(
                id: id,
                colorScheme: .light,
                background: Color(hex: "#F7F5F0"),
                surface: Color(hex: "#FFFFFF"),
                surfaceRaised: Color(hex: "#EFEDE6"),
                border: Color(hex: "#3A3833").opacity(0.14),
                sheen: [Color(hex: "#FFFFFF"), Color(hex: "#E7E2D6")],
                isDark: false)
        case .oledBlack:
            return KlyxThemePalette(
                id: id,
                colorScheme: .dark,
                background: Color.black,
                surface: Color(hex: "#0C0C0E"),
                surfaceRaised: Color(hex: "#141417"),
                border: Color(hex: "#F43F5E").opacity(0.28),
                sheen: [Color(hex: "#F43F5E").opacity(0.55), Color(hex: "#000000").opacity(0.0)],
                isDark: true)
        case .luna:
            return KlyxThemePalette(
                id: id,
                colorScheme: .light,
                background: Color(hex: "#ECEFF4"),
                surface: Color(hex: "#F7F8FA"),
                surfaceRaised: Color(hex: "#E2E6EC"),
                border: Color(hex: "#94A3B8").opacity(0.45),
                sheen: [Color(hex: "#FFFFFF"), Color(hex: "#C7D2FE").opacity(0.6)],
                isDark: false)
        case .flare:
            return KlyxThemePalette(
                id: id,
                colorScheme: .dark,
                background: Color(hex: "#1A0F0A"),
                surface: Color(hex: "#241410"),
                surfaceRaised: Color(hex: "#2F1B15"),
                border: Color(hex: "#FB923C").opacity(0.38),
                sheen: [Color(hex: "#FB923C").opacity(0.65), Color(hex: "#F43F5E").opacity(0.35)],
                isDark: true)
        }
    }
}

// MARK: - Background surface

/// Fills the available area with the theme background plus a whisper of its sheen.
/// Everything else draws above this; it never intercepts touches.
public struct KlyxThemeBackground: View {
    private let palette: KlyxThemePalette

    public init(theme: KlyxThemeID = .system) {
        self.palette = KlyxThemes.palette(for: theme)
    }

    public var body: some View {
        ZStack {
            palette.background
            RadialGradient(
                colors: [palette.sheen.first ?? .clear, .clear],
                center: .top,
                startRadius: 40,
                endRadius: 560
            )
            .opacity(palette.isDark ? 0.55 : 0.35)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Swatches

/// A single appearance swatch in the Appearance settings grid.
public struct KlyxThemeSwatch: View {
    public let theme: KlyxThemeID
    public let isSelected: Bool
    public let action: () -> Void

    public init(theme: KlyxThemeID, isSelected: Bool, action: @escaping () -> Void) {
        self.theme = theme
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                ZStack(alignment: .bottomTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: swatchGradient,
                                             startPoint: .topLeading,
                                             endPoint: .bottomTrailing))
                        .frame(width: 56, height: 40)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor : palette.border,
                                              lineWidth: isSelected ? 2 : 1)
                        )
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(3)
                    }
                }
                Text(theme.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(isSelected ? Color.accentColor.opacity(0.10) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(theme.title) theme")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var palette: KlyxThemePalette { KlyxThemes.palette(for: theme) }

    private var swatchGradient: [Color] {
        if theme == .system {
            return [adaptiveBackground, adaptiveGrouped]
        }
        return [palette.surfaceRaised, palette.background]
    }
}

/// A single accent dot in the Appearance settings grid.
public struct KlyxAccentSwatch: View {
    public let preset: KlyxAccentPreset
    public let isSelected: Bool
    public let action: () -> Void

    public init(preset: KlyxAccentPreset, isSelected: Bool, action: @escaping () -> Void) {
        self.preset = preset
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Circle()
                    .fill(preset.color)
                    .frame(width: 30, height: 30)
                    .overlay(
                        Circle().strokeBorder(Color.primary.opacity(isSelected ? 0.85 : 0.18),
                                              lineWidth: isSelected ? 2.5 : 1)
                    )
                    .overlay(
                        Group {
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    )
                Text(preset.title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.title) accent")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
