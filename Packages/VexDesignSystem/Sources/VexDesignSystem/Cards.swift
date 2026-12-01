//
//  Cards.swift
//  VexDesignSystem
//
//  Reusable surface cards, section headers, and VexSign identity card.
//

import VexShared
import SwiftUI

/// Rounded translucent surface card used across Settings, Discover, and Pre-Flight Audit.
public struct VexCard<Content: View>: View {
    public let cornerRadius: CGFloat
    public let padding: CGFloat
    @ViewBuilder public var content: () -> Content

    public init(cornerRadius: CGFloat = VexTokens.Radius.card,
                padding: CGFloat = VexTokens.Spacing.standard,
                @ViewBuilder content: @escaping () -> Content) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content
    }

    public var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.thinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.quaternary, lineWidth: 1)
            )
    }
}

/// Consistent section header helper with optional trailing badge or action.
public struct VexSectionHeader<Trailing: View>: View {
    public let title: String
    public let subtitle: String?
    @ViewBuilder public var trailing: () -> Trailing

    public init(_ title: String,
                subtitle: String? = nil,
                @ViewBuilder trailing: @escaping () -> Trailing) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: VexTokens.Spacing.small) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: VexTokens.Spacing.small)
            trailing()
        }
    }
}

public extension VexSectionHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) {
            EmptyView()
        }
    }
}

/// Shows VexSign's own name, artwork and published release feeds.
public struct VexSourceIdentityCard: View {
    public init() {}

    public var body: some View {
        VexCard {
            HStack(alignment: .top, spacing: 14) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: VexTokens.Radius.medium, style: .continuous))
                    .accessibilityLabel("VexSign logo")

                VStack(alignment: .leading, spacing: 6) {
                    Text(Vex.displayName)
                        .font(.headline)
                    Text("By Rayn Mahbub · @raynmahbub")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let websiteURL = URL(string: Vex.websiteURL) {
                        Link(destination: websiteURL) {
                            Label("Website / offline portal", systemImage: "globe")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let repositoryURL = URL(string: Vex.repositoryURL) {
                        Link(destination: repositoryURL) {
                            Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let sourceURL = URL(string: Vex.sourceCodeURL) {
                        Link(destination: sourceURL) {
                            Label("VexSign source", systemImage: "doc.text")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let stableURL = URL(string: Vex.sourceFeedURL) {
                        Link(destination: stableURL) {
                            Label("Stable release feed", systemImage: "arrow.up.right.square")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let betaURL = URL(string: Vex.betaFeedURL) {
                        Link(destination: betaURL) {
                            Label("Nightly release feed", systemImage: "moon.stars")
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }
}
