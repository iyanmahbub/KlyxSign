//
//  StatusPill.swift
//  KlyxSign/DesignSystem
//
//  Presentational status pill (green / amber / red / neutral) for audit cards and
//  health diagnostics. Deliberately dependency-free: takes strings and SemanticColor.
//

import Foundation
import SwiftUI

struct StatusPill: View {
    let title: String
    var systemImage: String?
    let tint: SemanticColor

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .foregroundStyle(tint.color)
        .background(tint.color.opacity(0.14), in: Capsule())
    }
}
