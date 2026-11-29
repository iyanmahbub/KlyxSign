//
//  Appearance.swift
//  KlyxShared
//
//  Serializable appearance preferences shared by the host, Services, and SwiftUI.
//  This file is intentionally Foundation-only; rendering remains in
//  Packages/KlyxDesignSystem and user controls remain behind AppearancePort.
//

import Foundation

public enum KlyxTheme: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case system
    case midnightViolet
    case graphite
    case paper
    case oledBlack
    case luna
    case flare

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .system: return "System"
        case .midnightViolet: return "Midnight Violet"
        case .graphite: return "Graphite"
        case .paper: return "Paper"
        case .oledBlack: return "OLED Black"
        case .luna: return "Luna"
        case .flare: return "Flare"
        }
    }

    /// Stable color data keeps the shared package independent of SwiftUI's `Color`.
    public var swatchHex: String {
        switch self {
        case .system: return "#F43F5E"
        case .midnightViolet: return "#8B5CF6"
        case .graphite: return "#51545C"
        case .paper: return "#F5F0E7"
        case .oledBlack: return "#09090B"
        case .luna: return "#C4B5FD"
        case .flare: return "#FB923C"
        }
    }
}

public enum KlyxAccentPreset: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case klyxCrimson
    case violet
    case blue
    case emerald
    case amber
    case cyan

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .klyxCrimson: return "Klyx Crimson"
        case .violet: return "Violet"
        case .blue: return "Blue"
        case .emerald: return "Emerald"
        case .amber: return "Amber"
        case .cyan: return "Cyan"
        }
    }

    public var hex: String {
        switch self {
        case .klyxCrimson: return "#F43F5E"
        case .violet: return "#8B5CF6"
        case .blue: return "#3B82F6"
        case .emerald: return "#10B981"
        case .amber: return "#F59E0B"
        case .cyan: return "#06B6D4"
        }
    }
}

public struct AppearanceSettings: Codable, Equatable, Sendable {
    public var theme: KlyxTheme
    public var accent: KlyxAccentPreset
    public var hapticsEnabled: Bool

    public init(theme: KlyxTheme = .system,
                accent: KlyxAccentPreset = .klyxCrimson,
                hapticsEnabled: Bool = true) {
        self.theme = theme
        self.accent = accent
        self.hapticsEnabled = hapticsEnabled
    }
}

/// A user-approved URL detected in the clipboard; no clipboard payload is exposed.
public struct ClipboardCandidate: Identifiable, Equatable, Sendable {
    public var url: URL
    public var id: String { url.absoluteString }
    public var displayName: String {
        if let host = url.host, !host.isEmpty { return host }
        return url.lastPathComponent.isEmpty ? url.absoluteString : url.lastPathComponent
    }

    public init(url: URL) {
        self.url = url
    }
}
