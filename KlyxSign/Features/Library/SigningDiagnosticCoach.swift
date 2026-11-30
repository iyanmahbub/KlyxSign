//
//  SigningDiagnosticCoach.swift
//  KlyxSign/Features/Library
//
//  Inline, actionable explanation for signing and delivery failures. The shared
//  planner supplies diagnosis and safe actions; this view only renders and emits
//  the selected action back to its caller.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SigningDiagnosticCoach: View {
    let diagnostic: SigningDiagnostic
    let technicalDetails: String
    let transcript: String
    let onAction: (SigningDiagnosticAction) -> Void

    private var accent: Color {
        switch diagnostic.severity {
        case .information: return Color.accentColor
        case .warning: return SemanticColor.warning.color
        case .blocker: return SemanticColor.critical.color
        }
    }

    private var symbol: String {
        switch diagnostic.severity {
        case .information: return "info.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .blocker: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: symbol)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(diagnostic.title)
                            .font(.subheadline.weight(.semibold))
                        Text(diagnostic.explanation)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }

                if !technicalDetails.isEmpty {
                    DisclosureGroup("Technical detail") {
                        Text(technicalDetails)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 4)
                    }
                    .font(.caption.weight(.medium))
                }

                HStack(spacing: 10) {
                    if let action = diagnostic.action {
                        Button {
                            onAction(action)
                        } label: {
                            Label(action.title, systemImage: action.systemImage)
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .tint(accent)
                    }
                    ShareLink(
                        item: transcript,
                        subject: Text("KlyxSign diagnostics"),
                        message: Text("KlyxSign OneView Pipeline transcript")
                    ) {
                        Label("Share log", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: KlyxTokens.Radius.card, style: .continuous)
                .stroke(accent.opacity(0.4), lineWidth: 1.2)
        )
        .accessibilityElement(children: .contain)
    }
}
