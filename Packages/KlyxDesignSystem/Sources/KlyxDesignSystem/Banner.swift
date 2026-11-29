//
//  Banner.swift
//  KlyxDesignSystem
//
//  Presentational banner component for host chrome. Takes plain strings and
//  semantic tints, never a model or service reference.
//

import SwiftUI

/// A non-modal strip that sits above content. Used for Safe Mode and for any
/// persistent state the user must be able to see while still using the screen.
public struct InlineBanner<Trailing: View>: View {
    public let systemImage: String
    public let title: String
    public let detail: String
    public let tint: SemanticColor
    @ViewBuilder public var trailing: () -> Trailing

    public init(systemImage: String,
                title: String,
                detail: String,
                tint: SemanticColor,
                @ViewBuilder trailing: @escaping () -> Trailing) {
        self.systemImage = systemImage
        self.title = title
        self.detail = detail
        self.tint = tint
        self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .top, spacing: KlyxTokens.Spacing.medium) {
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

            Spacer(minLength: KlyxTokens.Spacing.small)
            trailing()
        }
        .padding(.horizontal, KlyxTokens.Spacing.standard)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
    }
}
