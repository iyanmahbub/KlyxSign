//
//  Banner.swift
//  KlyxSign/DesignSystem
//
//  Presentational components for host chrome. Deliberately dependency-free: they take
//  strings and booleans, never a model object, so they can be rendered in a preview and
//  cannot become a back door into a service.
//
//  Colour comes from `SemanticColor`, a small enum that maps to system colours. The
//  vendored `Theme` (Engines/KlyxSignerUI/Sources/Theme.swift) is what the embedded
//  screens use; referencing it here would couple our chrome to an engine resource, and
//  the two palettes are intentionally close rather than identical.
//

import SwiftUI

enum SemanticColor {
    case neutral
    case positive
    case warning
    case critical
    case accent

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .positive: return .green
        case .warning: return .orange
        case .critical: return .red
        case .accent: return .accentColor
        }
    }
}

/// A non-modal strip that sits above content. Used for Safe Mode and for any future
/// persistent state the user must be able to see while still using the screen.
struct InlineBanner<Trailing: View>: View {
    let systemImage: String
    let title: String
    let detail: String
    let tint: SemanticColor
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: systemImage)
                .font(.title3)
                .foregroundStyle(tint.color)

            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}

extension InlineBanner where Trailing == EmptyView {
    init(systemImage: String, title: String, detail: String, tint: SemanticColor) {
        self.init(systemImage: systemImage, title: title, detail: detail, tint: tint) { EmptyView() }
    }
}

/// One-line status with a coloured dot. Replaces the ad-hoc HStacks that were duplicated
/// across the certificate and transfer panels.
struct StatusRow: View {
    let text: String
    let tone: SemanticColor

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(tone.color)
                .frame(width: 8, height: 8)
            Text(text).font(.caption)
        }
        .accessibilityElement(children: .combine)
    }
}
