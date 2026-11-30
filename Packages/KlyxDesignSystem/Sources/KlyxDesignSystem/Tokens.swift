//
//  Tokens.swift
//  KlyxDesignSystem
//
//  Reusable spacing, corner radius, and semantic color tokens for host chrome.
//  Deliberately dependency-free: depends only on SwiftUI.
//

import SwiftUI

public enum KlyxTokens {
    public enum Spacing {
        public static let xSmall: CGFloat = 4
        public static let small: CGFloat = 8
        public static let medium: CGFloat = 12
        public static let standard: CGFloat = 16
        public static let large: CGFloat = 24
    }

    public enum Radius {
        public static let small: CGFloat = 10
        public static let medium: CGFloat = 14
        public static let card: CGFloat = 18
    }

    public enum Brand {
        /// Klyx Crimson — the brand accent. Mirrors `#F43F5E`.
        public static let accent: Color = Color(hex: "#F43F5E")
        public static let accentHex = "#F43F5E"
    }
}

public enum SemanticColor: Sendable {
    case neutral
    case positive
    case warning
    case critical

    public var color: Color {
        switch self {
        case .neutral: return .secondary
        case .positive: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }
}
