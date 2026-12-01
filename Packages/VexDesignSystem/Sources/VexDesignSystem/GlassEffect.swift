//
//  GlassEffect.swift
//  VexDesignSystem
//
//  iOS 27 "Liquid Glass" helpers with a full fallback ladder:
//
//    1. `accessibilityReduceTransparency`
//         -> solid high-contrast surface, no translucency at all
//    2. iOS 26.0+ SDK behind #available
//         -> `.glassEffect(.regular.interactive(), in:)` inside a
//            `GlassEffectContainer` so adjacent shapes morph into one another
//    3. iOS 16–25
//         -> `.ultraThinMaterial` with a hairline stroke
//
//  Every floating control in the app (mini-player, telemetry pills, the clipboard
//  banner, floating toolbars) routes through these so the degradation path is
//  identical everywhere.
//

import VexShared
import SwiftUI

/// Wraps adjacent glass shapes so they share one continuous Liquid Glass surface
/// on iOS 26+. On earlier systems this is transparent (shapes render individually).
public struct VexGlassContainer<Content: View>: View {
    private let spacing: CGFloat
    @ViewBuilder private let content: () -> Content

    public init(spacing: CGFloat = 16, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content() }
        } else {
            content()
        }
    }
}

/// The shared modifier. Prefer the `vexGlass(in:interactive:)` extension.
public struct VexGlassEffectModifier<S: Shape>: ViewModifier {
    private let shape: S
    private let interactive: Bool
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(shape: S, interactive: Bool = true) {
        self.shape = shape
        self.interactive = interactive
    }

    private var prefersHighContrastSolidSurface: Bool {
        reduceTransparency || colorSchemeContrast == .increased
    }

    public func body(content: Content) -> some View {
        if prefersHighContrastSolidSurface {
            // Solid, high-contrast fallback: no translucency, strong border.
            content
                .background(Self.solidSurface, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.38), lineWidth: 1.5))
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(0.12), lineWidth: 1))
        }
    }

    /// Solid surface honoring the active color scheme; pure black under OLED themes
    /// is applied by the surrounding `VexThemeBackground`, not here.
    static var solidSurface: Color {
        #if canImport(UIKit)
        return Color(.secondarySystemGroupedBackground)
        #else
        return Color(white: 0.16)
        #endif
    }
}

public extension View {
    /// Applies the Vex glass treatment to `content` inside `shape`.
    func vexGlass<S: Shape>(in shape: S, interactive: Bool = true) -> some View {
        modifier(VexGlassEffectModifier(shape: shape, interactive: interactive))
    }

    /// Convenience for the common capsule case.
    func vexGlassCapsule(interactive: Bool = true) -> some View {
        vexGlass(in: Capsule(), interactive: interactive)
    }

    /// Convenience for the common rounded-rectangle case.
    func vexGlassCard(cornerRadius: CGFloat = VexTokens.Radius.card, interactive: Bool = true) -> some View {
        vexGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), interactive: interactive)
    }

    /// iOS 26+ scroll-edge effect: beneath floating toolbars, the content fades
    /// softly instead of hard-clipping. No-op elsewhere.
    @ViewBuilder
    func vexScrollEdgeSoft(for edges: Edge.Set = .top) -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.soft, for: edges)
        } else {
            self
        }
    }
}
