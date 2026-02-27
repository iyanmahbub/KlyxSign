//
//  RouteFallbackSection.swift
//  KlyxSign/Features/Library
//
//  Renders the fallback actions `RouteFallbackPlanner` suggests on the Smart
//  Routing sheet. Strict Foundation + SwiftUI only: the section receives plain
//  DTOs and an action closure, so the arch checker has nothing to catch and
//  the policy itself stays unit-testable in KlyxShared.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct RouteFallbackSection: View {
    let actions: [RouteFallbackAction]
    let running: Bool
    let onAction: (RouteFallbackAction) -> Void

    var body: some View {
        if !actions.isEmpty {
            Section("Fallback actions") {
                ForEach(actions) { action in
                    fallbackRow(action)
                }
            }
        }
    }

    private func fallbackRow(_ action: RouteFallbackAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(action.buttonTitle, systemImage: action.systemImage)
                .font(.callout.weight(.semibold))
            Text(action.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                onAction(action)
            } label: {
                Text("Apply")
                    .font(.callout.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .disabled(running)
        }
        .padding(.vertical, 2)
    }
}
