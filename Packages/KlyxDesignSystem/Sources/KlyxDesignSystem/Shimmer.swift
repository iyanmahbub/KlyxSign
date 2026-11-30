//
//  Shimmer.swift
//  KlyxDesignSystem
//
//  A restrained loading shimmer that stops when Reduce Motion is enabled.
//

import SwiftUI

public struct KlyxShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = 0

    public init() {}

    public func body(content: Content) -> some View {
        content
            .overlay {
                if !reduceMotion {
                    GeometryReader { geometry in
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.26), .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: max(36, geometry.size.width * 0.48))
                        .offset(x: (phase * 1.6 - 0.5) * geometry.size.width)
                    }
                    .mask(content)
                    .accessibilityHidden(true)
                }
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                    phase = 1
                }
            }
            .onChange(of: reduceMotion) { shouldReduce in
                if shouldReduce {
                    phase = 0
                } else {
                    withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                        phase = 1
                    }
                }
            }
    }
}

public extension View {
    func klyxShimmer() -> some View {
        modifier(KlyxShimmerModifier())
    }
}
