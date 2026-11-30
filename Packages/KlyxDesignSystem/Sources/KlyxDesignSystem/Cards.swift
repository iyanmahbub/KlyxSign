//
//  Cards.swift
//  KlyxDesignSystem
//
//  Reusable surface cards, section headers, and KlyxSign identity card.
//

import KlyxShared
import SwiftUI

/// Rounded translucent surface card used across Settings, Discover, and Pre-Flight Audit.
public struct KlyxCard<Content: View>: View {
    public let cornerRadius: CGFloat
    public let padding: CGFloat
    @ViewBuilder public var content: () -> Content

    public init(cornerRadius: CGFloat = KlyxTokens.Radius.card,
                padding: CGFloat = KlyxTokens.Spacing.standard,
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
public struct KlyxSectionHeader<Trailing: View>: View {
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
        HStack(alignment: .firstTextBaseline, spacing: KlyxTokens.Spacing.small) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: KlyxTokens.Spacing.small)
            trailing()
        }
    }
}

public extension KlyxSectionHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) {
            EmptyView()
        }
    }
}

/// Shows KlyxSign's own name, artwork and published release feeds.
public struct KlyxSourceIdentityCard: View {
    public init() {}

    public var body: some View {
        KlyxCard {
            HStack(alignment: .top, spacing: 14) {
                Image("Logo")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: KlyxTokens.Radius.medium, style: .continuous))
                    .accessibilityLabel("KlyxSign logo")

                VStack(alignment: .leading, spacing: 6) {
                    Text(Klyx.displayName)
                        .font(.headline)
                    Text("By Rayn Mahbub · @raynmahbub")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    if let websiteURL = URL(string: Klyx.websiteURL) {
                        Link(destination: websiteURL) {
                            Label("Website / offline portal", systemImage: "globe")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let repositoryURL = URL(string: Klyx.repositoryURL) {
                        Link(destination: repositoryURL) {
                            Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let sourceURL = URL(string: Klyx.sourceCodeURL) {
                        Link(destination: sourceURL) {
                            Label("KlyxSign source", systemImage: "doc.text")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let stableURL = URL(string: Klyx.sourceFeedURL) {
                        Link(destination: stableURL) {
                            Label("Stable release feed", systemImage: "arrow.up.right.square")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    if let betaURL = URL(string: Klyx.betaFeedURL) {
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
