//
//  OneViewPipelineSheet.swift
//  KlyxSign/Features/Signing
//
//  The full pipeline view: interactive 4-stage stepper (Inspect → Sign → Deliver →
//  Verify), a collapsible monospaced engine log console, a live progress readout,
//  and the explicit "Handed off to iOS — Check Home Screen" confirmation card with
//  Retry/Share recovery actions.
//
//  Reads the pipeline through `PipelineProgressPort`; performs no signing work.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct OneViewPipelineSheet: View {
    @EnvironmentObject private var deps: DependencyContainer
    @Environment(\.dismiss) private var dismiss

    private var pipeline: PipelineProgressPort { deps.pipeline }

    var body: some View {
        NavigationStack {
            ScrollView {
                OneViewPipelineContent()
                    .padding(16)
            }
            .klyxScrollEdgeSoft()
            .navigationTitle("OneView Pipeline")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        // Closing a finished run clears the mini-player; the log is kept.
                        if !pipeline.isJobActive { pipeline.reset() }
                        dismiss()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        pipeline.clearLog()
                    } label: {
                        Label("Clear log", systemImage: "trash")
                    }
                    .disabled(pipeline.events.isEmpty)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }
}

/// Shared pipeline dashboard rendered both in the standalone mini-player sheet
/// and inline in the unified IPA review sheet. The import flow therefore has one
/// presentation surface without duplicating progress, stepper, log, or recovery UI.
struct OneViewPipelineContent: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var logExpanded = false

    private var pipeline: PipelineProgressPort { deps.pipeline }

    var body: some View {
        VStack(spacing: 14) {
            headerCard
            stepperCard
            engineLogCard
            if pipeline.handoffReady {
                handoffCard
            } else if pipeline.lastRunFailed {
                failureCard
            }
        }
    }

    private var stepperItems: [KlyxStageStepItem] {
        PipelineStage.allCases.map { stage in
            KlyxStageStepItem(id: stage.rawValue,
                              title: stage.title,
                              detail: stage.detail,
                              systemImage: stage.systemImage,
                              state: pipeline.stageState(for: stage).klyxStageState)
        }
    }

    // MARK: - Header

    private var headerCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 44, height: 44)
                        Image(systemName: pipeline.job?.systemImageName ?? "signature")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(headerTitle)
                            .font(.headline)
                            .lineLimit(1)
                        Text(statusLine)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .monospacedDigit()
                    }
                    Spacer()
                    if pipeline.isJobActive {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            VStack(alignment: .trailing, spacing: 0) {
                                Text(pipeline.elapsedText(now: context.date))
                                    .font(.system(.title3, design: .monospaced).weight(.bold))
                                    .monospacedDigit()
                                Text("elapsed")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if pipeline.isJobActive {
                    ProgressView(value: pipeline.progress)
                        .tint(.accentColor)
                        .accessibilityLabel("Overall progress")
                        .accessibilityValue("\(Int(pipeline.progress * 100)) percent")
                }
            }
        }
    }

    private var outcomeMessage: String? {
        switch pipeline.outcome {
        case .finished(let message), .failed(let message):
            return message
        case .none:
            return nil
        }
    }

    private var headerTitle: String {
        let subject = pipeline.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        if pipeline.handoffReady { return "Delivered to iOS" }
        if !subject.isEmpty { return subject }
        return pipeline.job?.title ?? "Idle"
    }

    private var statusLine: String {
        if pipeline.handoffReady { return "Waiting on SpringBoard…" }
        if let job = pipeline.job {
            let pct = "\(Int(pipeline.progress * 100))%"
            let status = pipeline.status.isEmpty ? job.title : pipeline.status
            return "\(pct) · \(status)"
        }
        if pipeline.lastRunFailed { return "Run failed — see log" }
        return "Idle — start a signing job to light the pipeline"
    }

    // MARK: - Stepper

    private var stepperCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 10) {
                KlyxSectionHeader("OneView Pipeline",
                                  subtitle: "Inspect → Sign → Deliver → Verify")
                KlyxStageStepper(items: stepperItems)
            }
        }
    }

    // MARK: - Engine log

    private var engineLogCard: some View {
        KlyxCard {
            DisclosureGroup(isExpanded: $logExpanded) {
                if pipeline.events.isEmpty {
                    Text("No engine output yet. Run a signing job to capture the transcript.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 3) {
                            ForEach(pipeline.events) { event in
                                Text(logLine(event))
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                        .padding(8)
                    }
                    .frame(maxHeight: 220)
                    .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .padding(.top, 6)
                }
            } label: {
                KlyxSectionHeader("Engine log",
                                  subtitle: "\(pipeline.events.count) event\(pipeline.events.count == 1 ? "" : "s")")
            }
        }
    }

    private func logLine(_ event: PipelineEvent) -> String {
        let stamp = event.at.formatted(date: .omitted, time: .standard)
        let stage = event.stage.map { $0.title.uppercased() } ?? "·"
        let message = redacted(event.message)
        return "[\(stamp)] [\(stage)] \(message)"
    }

    /// Redacts the user's home path and any bundle identifiers' middle labels when
    /// Streamer/Redaction mode is on.
    private func redacted(_ message: String) -> String {
        guard deps.appearance.preferences.streamerRedaction else { return message }
        var out = message
        if let range = out.range(of: #"/(var/mobile|Users|private)/[^\s]*"#, options: .regularExpression) {
            out.replaceSubrange(range, with: "<path>")
        }
        return out
    }

    // MARK: - Handoff confirmation

    private var handoffCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    Image(systemName: "iphone.and.arrow.forward")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(.green)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Handed off to iOS")
                            .font(.title3.weight(.bold))
                        Text("Check your Home Screen — iOS decides when the install finishes. Do not force-quit KlyxSign yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                HStack(spacing: 10) {
                    if let retry = pipeline.retryHandler {
                        Button {
                            deps.feedback.selection()
                            retry()
                        } label: {
                            Label("Retry install", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    ShareLink(item: pipeline.logTranscript(),
                              subject: Text("KlyxSign install log"),
                              message: Text("OneView Pipeline transcript")) {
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
                .stroke(Color.green.opacity(0.45), lineWidth: 1.25)
        )
    }

    private var failureCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 12) {
                Label("The run failed", systemImage: "xmark.octagon.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                Text(outcomeMessage ?? "See the engine log for the failing stage.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 10) {
                    if let retry = pipeline.retryHandler {
                        Button {
                            deps.feedback.selection()
                            retry()
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                    }
                    ShareLink(item: pipeline.logTranscript(),
                              subject: Text("KlyxSign failure log"),
                              message: Text("OneView Pipeline transcript")) {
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
                .stroke(Color.red.opacity(0.45), lineWidth: 1.25)
        )
    }
}

private extension KlyxJob {
    var systemImageName: String {
        switch self {
        case .download: return "arrow.down.circle"
        case .sign: return "signature"
        case .install: return "paperplane.fill"
        case .renewal: return "arrow.triangle.2.circlepath"
        case .pairing: return "iphone.and.arrow.forward"
        }
    }

}

private extension PipelineStageState {
    var klyxStageState: KlyxStageState {
        switch self {
        case .pending: return .pending
        case .active: return .active
        case .done: return .done
        case .failed: return .failed
        }
    }
}
