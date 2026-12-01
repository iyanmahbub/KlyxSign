//
//  Appearance.swift
//  VexShared
//
//  User-facing appearance and experience preferences: the seven curated themes,
//  the accent presets (defaulting to Vex Crimson `#F43F5E`), the configurable
//  launch tab, tab order / icon-only mode, and the experience switches
//  (Game Mode, Streamer/Redaction Mode, Live Activities, Haptics).
//
//  Foundation-only value types. `Features/` reads and writes these exclusively
//  through `AppearancePort`; persistence lives in `Services/AppearancePreferencesService`.
//

import Foundation

/// Stable string identifiers for the four host tabs. Used for the persisted
/// launch tab and tab order so raw `Int` values never leak into storage.
public enum VexTabID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case discover, containers, sources, settings
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .discover: return "Discover"
        case .containers: return "Containers"
        case .sources: return "Sources"
        case .settings: return "Settings"
        }
    }
}

/// The seven curated VexSign themes. `system` follows the OS light/dark setting;
/// every other theme forces a specific scheme. Raw values are stable storage keys.
public enum VexThemeID: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case system
    case midnightViolet = "midnight-violet"
    case graphite
    case paper
    case oledBlack = "oled-black"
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

    public var subtitle: String {
        switch self {
        case .system: return "Follows your device"
        case .midnightViolet: return "Deep violet glass"
        case .graphite: return "Neutral dark metal"
        case .paper: return "Warm light canvas"
        case .oledBlack: return "True black, saves power"
        case .luna: return "Silver moonlight"
        case .flare: return "Ember gradient"
        }
    }

    public var systemImage: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .midnightViolet: return "moon.stars.fill"
        case .graphite: return "circle.grid.2x2.fill"
        case .paper: return "doc.text.fill"
        case .oledBlack: return "moon.fill"
        case .luna: return "sparkle"
        case .flare: return "flame.fill"
        }
    }

    /// Which color scheme this theme forces. `.system` asks the OS.
    public var schemeHint: VexColorSchemeHint {
        switch self {
        case .system: return .system
        case .midnightViolet, .graphite, .oledBlack, .flare: return .dark
        case .paper, .luna: return .light
        }
    }
}

public enum VexColorSchemeHint: String, CaseIterable, Codable, Hashable, Sendable {
    case system, light, dark
}

/// Accent presets. `vexCrimson` (`#F43F5E`) is the brand default and must never
/// change; the remaining presets are curated to stay distinct from the themes.
public enum VexAccentPreset: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case vexCrimson = "vex-crimson"
    case emberOrange = "ember-orange"
    case solarGold = "solar-gold"
    case mintLeaf = "mint-leaf"
    case oceanBlue = "ocean-blue"
    case orchidPurple = "orchid-purple"
    case roseQuartz = "rose-quartz"
    case graphiteSteel = "graphite-steel"

    public var id: String { rawValue }

    /// Hex string as published (`#F43F5E` style).
    public var hex: String {
        switch self {
        case .vexCrimson: return "#F43F5E"
        case .emberOrange: return "#FB923C"
        case .solarGold: return "#FACC15"
        case .mintLeaf: return "#34D399"
        case .oceanBlue: return "#38BDF8"
        case .orchidPurple: return "#C084FC"
        case .roseQuartz: return "#FB7185"
        case .graphiteSteel: return "#9CA3AF"
        }
    }

    public var title: String {
        switch self {
        case .vexCrimson: return "Vex Crimson"
        case .emberOrange: return "Ember"
        case .solarGold: return "Solar"
        case .mintLeaf: return "Mint"
        case .oceanBlue: return "Ocean"
        case .orchidPurple: return "Orchid"
        case .roseQuartz: return "Rose"
        case .graphiteSteel: return "Steel"
        }
    }

    /// sRGB components in 0...1, parsed from `hex` at compile-known sites.
    /// Keeping a dedicated struct here means no consumer re-parses strings at runtime.
    public var rgb: VexRGB {
        let raw = hex.dropFirst()
        var value: UInt64 = 0
        Scanner(string: String(raw)).scanHexInt64(&value)
        return VexRGB(red: Double((value >> 16) & 0xFF) / 255.0,
                       green: Double((value >> 8) & 0xFF) / 255.0,
                       blue: Double(value & 0xFF) / 255.0)
    }

    public static let brandDefault: VexAccentPreset = .vexCrimson
}

/// The import action bound to the Containers `+` toolbar button. Long-pressing the
/// button switches between the four, and the choice is persisted.
public enum VexPlusAction: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case files, url, lan, qr

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .files: return "Files Picker"
        case .url: return "Direct URL"
        case .lan: return "LAN Uploader"
        case .qr: return "QR Scanner"
        }
    }

    public var systemImage: String {
        switch self {
        case .files: return "folder"
        case .url: return "link"
        case .lan: return "wifi.router"
        case .qr: return "qrcode.viewfinder"
        }
    }
}

/// The complete appearance + experience surface. Persisted as JSON by the
/// `AppearancePort` adapter; `validated()` clamps anything off a hand-edited
/// payload so a corrupt store can never wedge the tab bar.
public struct VexAppearancePreferences: Codable, Equatable, Sendable {
    public var theme: VexThemeID
    public var accent: VexAccentPreset
    public var launchTab: VexTabID
    public var iconOnlyTabBar: Bool
    public var tabOrder: [VexTabID]
    public var gameMode: Bool
    public var streamerRedaction: Bool
    public var liveActivities: Bool
    public var haptics: Bool
    public var plusAction: VexPlusAction

    public init(theme: VexThemeID = .system,
                accent: VexAccentPreset = .brandDefault,
                launchTab: VexTabID = .discover,
                iconOnlyTabBar: Bool = false,
                tabOrder: [VexTabID] = VexTabID.allCases,
                gameMode: Bool = false,
                streamerRedaction: Bool = false,
                liveActivities: Bool = true,
                haptics: Bool = true,
                plusAction: VexPlusAction = .files) {
        self.theme = theme
        self.accent = accent
        self.launchTab = launchTab
        self.iconOnlyTabBar = iconOnlyTabBar
        self.tabOrder = tabOrder
        self.gameMode = gameMode
        self.streamerRedaction = streamerRedaction
        self.liveActivities = liveActivities
        self.haptics = haptics
        self.plusAction = plusAction
    }

    public static let `default` = VexAppearancePreferences()

    /// Deduplicates the stored order and re-appends any missing tabs so the tab bar
    /// can never drop a destination, even after a downgrade or a hand-edited store.
    public func validated() -> VexAppearancePreferences {
        var seen = Set<VexTabID>()
        var order: [VexTabID] = []
        for tab in tabOrder where seen.insert(tab).inserted {
            order.append(tab)
        }
        for tab in VexTabID.allCases where !seen.contains(tab) {
            order.append(tab)
        }
        var copy = self
        copy.tabOrder = order
        return copy
    }

    /// Moves a tab one slot up (-1) or down (+1) in the persisted order.
    /// Returns nil when the tab is already at the edge (i.e. nothing to do).
    public static func move(_ tab: VexTabID, in order: [VexTabID], offset: Int) -> [VexTabID]? {
        guard let index = order.firstIndex(of: tab) else { return nil }
        let target = index + offset
        guard order.indices.contains(target) else { return nil }
        var copy = order
        copy.swapAt(index, target)
        return copy
    }
}

/// sRGB components of a `VexAccentPreset` in 0...1.
public struct VexRGB: Hashable, Sendable {
    public let red: Double
    public let green: Double
    public let blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }
}
