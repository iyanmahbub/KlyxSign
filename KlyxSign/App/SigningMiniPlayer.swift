//
//  SigningMiniPlayer.swift
//  KlyxSign/App
//
//  The persistent signing mini-player: a slim, tappable Liquid Glass pill docked
//  directly above the tab bar whenever a signing/install/download job is active
//  (or an install handoff is awaiting verification). Tapping it expands the full
//  OneView Pipeline sheet.
//
//  It reads `JobPipelineCenter` (App layer) and never talks to an engine directly.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SigningMiniPlayer: View {
    @ObservedObject private var pipeline = JobPipelineCenter.shared
    var canExpand = true
    var onExpand: () -> Void

    var body: some View {
        if pipeline.isJobActive || pipeline.handoffReady {
            Button(action: onExpand) {
                pill
            }
            .buttonStyle(.plain)
            .disabled(!canExpand)
            .accessibilityLabel(accessibilityText)
            .accessibilityHint(canExpand
                               ? "Opens the full pipeline"
                               : "The open IPA review already contains the OneView Pipeline")
        }
    }

    private var pill: some View {
        KlyxGlassContainer(spacing: 12) {
            HStack(spacing: 12) {
                progressRing

                VStack(alignment: .leading, spacing: 1) {
                    Text(headline)
                        .font(.system(.caption, design: .rounded).weight(.bold))
                        .lineLimit(1)
                    Text(subline)
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .monospacedDigit()
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if pipeline.handoffReady {
                    Image(systemName: "iphone")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Text("\(Int(pipeline.progress * 100))%")
                        .font(.system(.caption, design: .monospaced).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(Color.accentColor)
                }

                Image(systemName: "chevron.up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .klyxGlassCard(cornerRadius: 22, interactive: true)
        }
        .padding(.horizontal, 4)
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }

    private var progressRing: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(0.02, pipeline.progress))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.3), value: pipeline.progress)
            if pipeline.handoffReady {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var headline: String {
        if pipeline.handoffReady { return "Handed off to iOS" }
        let subject = pipeline.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty ? (pipeline.job?.title ?? "Working") : subject
    }

    private var subline: String {
        if pipeline.handoffReady { return "Check your Home Screen" }
        let status = pipeline.status.trimmingCharacters(in: .whitespacesAndNewlines)
        let elapsed = pipeline.elapsedText(now: Date())
        if status.isEmpty { return "\(elapsed) elapsed" }
        return "\(status) · \(elapsed)"
    }

    private var accessibilityText: String {
        if pipeline.handoffReady {
            return "Install handed off to iOS. Check your Home Screen."
        }
        return "\(headline), \(Int(pipeline.progress * 100)) percent."
    }
}
