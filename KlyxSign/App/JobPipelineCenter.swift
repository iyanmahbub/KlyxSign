//
//  JobPipelineCenter.swift
//  KlyxSign/App
//
//  App-layer implementation of `PipelineProgressPort` — the OneView pipeline state
//  hub. The only writer is `DependencyContainer.report(job:progress:subject:status:)`
//  (the same funnel that drives Live Activity / Klyx Pulse), so the mini-player,
//  the pipeline sheet and the activity stay consistent with each other.
//
//  The port is declared in KlyxShared; this file is the sole source of the
//  implementation and the in-memory ordering.
//

import Combine
import Foundation
import KlyxShared

@MainActor
final class JobPipelineCenter: ObservableObject, PipelineProgressPort {
    static let shared = JobPipelineCenter()

    // MARK: - Published state

    @Published private(set) var isJobActive = false
    @Published private(set) var job: KlyxJob?
    @Published private(set) var progress: Double = 0
    @Published private(set) var subject: String = ""
    @Published private(set) var status: String = ""
    @Published private(set) var handoffReady = false
    @Published private(set) var lastRunFailed = false
    @Published private(set) var outcome: PipelineRunOutcome?
    @Published private(set) var events: [PipelineEvent] = []
    @Published private(set) var startedAt: Date?
    @Published private(set) var stageStates: [PipelineStageState] = Array(repeating: .pending, count: PipelineStage.allCases.count)
    @Published private(set) var lastLogLine: String = ""

    /// Installed by the install flow; the handoff / failure card invokes it.
    var retryHandler: (() -> Void)?

    private var lastEventKey: (stage: PipelineStage?, message: String)?

    // MARK: - Funnel entry point

    /// The single writer for pipeline state. Called by `DependencyContainer.report`.
    func record(job: KlyxJob?, progress: Double, subject: String, status: String) {
        if let job {
            // Maintenance jobs (renewal, pairing) light the activity but not the pipeline.
            if !job.mapsToPipeline {
                self.job = job
                self.isJobActive = !StringMarker.isFailure(status) && !StringMarker.isFinished(status)
                if status == "Failed" || status.lowercased().hasPrefix("failed") {
                    lastRunFailed = true
                    outcome = .failed(message: subject.isEmpty ? "The job failed." : subject)
                } else if status == "Finished" || status == "Done" || status == "Completed" {
                    outcome = .finished(message: subject.isEmpty ? "Finished." : subject)
                }
                if status == "Finished" || status == "Done" || status == "Completed" || status == "Failed" {
                    isJobActive = false
                }
                return
            }

            if job != self.job || (!isJobActive && StringMarker.isStartMarker(status, for: job)) {
                beginRun(for: job, subject: subject)
            }
            self.job = job
            isJobActive = true
            lastRunFailed = false
        }

        let clamped = min(max(progress, 0), 1)
        self.progress = clamped
        if !subject.isEmpty { self.subject = subject }
        if !status.isEmpty { self.status = status }

        // Derive stage activation from the funnel. Signing reports 0…1; download and
        // install share the range but occupy different stages.
        switch self.job {
        case .some(.sign):
            advance(to: .sign, detail: status.isEmpty ? nil : status)
        case .some(.download):
            advance(to: .inspect, detail: status.isEmpty ? nil : status)
        case .some(.install):
            advanceInstall(progress: clamped, status: status)
        case .some(.renewal), .some(.pairing):
            // Maintenance jobs light the activity indicator but never advance stages.
            break
        case .none:
            break
        }

        if status == "Failed" || status.lowercased().hasPrefix("failed") {
            isJobActive = false
            lastRunFailed = true
            if let idx = activeStageIndex { mark(stageAt: idx, state: .failed) }
            appendEvent(stage: activeStage, message: status.isEmpty ? "Failed." : status)
            outcome = .failed(message: subject.isEmpty ? status : subject)
            return
        }

        if StringMarker.isFinished(status) {
            // A download completes quietly; sign and install complete the chain.
            if self.job == .download {
                markStageDone(.inspect, message: status)
                isJobActive = false
            } else {
                completeRun()
            }
        }
    }

    // MARK: - Install handoff

    /// Called by the install flow once iOS has been asked to install the signed IPA.
    func markHandoffReady(subject: String) {
        handoffReady = true
        isJobActive = false
        lastRunFailed = false
        self.subject = subject
        self.status = "Handed off to iOS"
        for stage in PipelineStage.allCases { mark(stage, state: .done) }
        appendEvent(stage: .verify, message: "Handed off to iOS — Check Home Screen")
        outcome = .finished(message: subject)
    }

    // MARK: - Reads

    func stageState(for stage: PipelineStage) -> PipelineStageState {
        stageStates[stage.rawValue]
    }

    /// `m:ss` since the run began, or `—` when idle.
    func elapsedText(now: Date = Date()) -> String {
        guard let startedAt else { return "—" }
        let seconds = max(0, Int(now.timeIntervalSince(startedAt)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    func logTranscript() -> String {
        let header = "KlyxSign OneView Pipeline — \(Date().formatted(date: .abbreviated, time: .standard))"
        let body = events.map { event in
            let stamp = event.at.formatted(date: .omitted, time: .standard)
            let stage = event.stage?.title.uppercased() ?? "·"
            return "[\(stamp)] [\(stage)] \(event.message)"
        }.joined(separator: "\n")
        return body.isEmpty ? header : header + "\n\n" + body
    }

    func clearLog() {
        events.removeAll()
        lastLogLine = ""
        lastEventKey = nil
    }

    /// Clears the finished-run presentation state (the log is kept).
    func reset() {
        isJobActive = false
        job = nil
        progress = 0
        subject = ""
        status = ""
        handoffReady = false
        lastRunFailed = false
        outcome = nil
        startedAt = nil
        stageStates = Array(repeating: .pending, count: PipelineStage.allCases.count)
        retryHandler = nil
    }

    // MARK: - Run lifecycle

    private func beginRun(for job: KlyxJob, subject: String) {
        self.job = job
        isJobActive = true
        progress = 0
        self.subject = subject
        status = ""
        handoffReady = false
        lastRunFailed = false
        outcome = nil
        startedAt = Date()
        stageStates = Array(repeating: .pending, count: PipelineStage.allCases.count)
        activeStage = nil
        appendEvent(stage: nil, message: "Run started — \(job.title)")
    }

    private func completeRun() {
        for stage in PipelineStage.allCases { mark(stage, state: .done) }
        activeStage = nil
        isJobActive = false
        outcome = .finished(message: subject.isEmpty ? "Finished." : subject)
    }

    private var activeStage: PipelineStage?
    private var activeStageIndex: Int? { activeStage?.rawValue }

    // MARK: - Stage transitions

    private func advance(to stage: PipelineStage, detail: String?) {
        if let current = activeStage, current != stage {
            // Funnel moved past a stage without an explicit completion marker.
            mark(current, state: .done)
        }
        activeStage = stage
        mark(stage, state: .active)
        if let detail, !detail.isEmpty { markDetail(stage, detail: detail) }
    }

    /// Install maps onto Deliver → Verify: the last 10% of a funnelled install is the
    /// wait for iOS to take over, which is the Verify stage.
    private func advanceInstall(progress: Double, status: String) {
        if progress < 0.9 {
            advance(to: .deliver, detail: status.isEmpty ? nil : status)
        } else {
            advance(to: .verify, detail: status.isEmpty ? nil : status)
        }
        mark(.inspect, state: .done)
        mark(.sign, state: .done)
    }

    private func mark(_ stage: PipelineStage, state: PipelineStageState) {
        stageStates[stage.rawValue] = state
        if state == .done || state == .failed || state == .active {
            let detail = stageDetail(stage)
            appendEvent(stage: stage, message: detail)
        }
    }

    private func mark(stageAt index: Int, state: PipelineStageState) {
        guard PipelineStage.allCases.indices.contains(index) else { return }
        mark(PipelineStage.allCases[index], state: state)
    }

    private func markStageDone(_ stage: PipelineStage, message: String) {
        stageStates[stage.rawValue] = .done
        appendEvent(stage: stage, message: message)
    }

    private func markDetail(_ stage: PipelineStage, detail: String) {
        appendEvent(stage: stage, message: detail)
    }

    private func stageDetail(_ stage: PipelineStage) -> String {
        switch stageStates[stage.rawValue] {
        case .active: return "Running — \(status.isEmpty ? stage.detail : status)"
        case .done: return "Complete"
        case .failed: return "Failed"
        case .pending: return stage.detail
        }
    }

    // MARK: - Log ring

    private func appendEvent(stage: PipelineStage?, message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = (stage, trimmed)
        if let last = lastEventKey, last == key { return }
        lastEventKey = key
        events.append(PipelineEvent(stage: stage, message: trimmed))
        if events.count > 200 { events.removeFirst(events.count - 200) }
        lastLogLine = trimmed
    }
}

// MARK: - String helpers

private enum StringMarker {
    static func isFinished(_ status: String) -> Bool {
        let lowered = status.lowercased()
        return status == "Finished" || status == "Done" || status == "Completed"
            || lowered.contains("finished") || lowered.contains("complete")
    }

    static func isFailure(_ status: String) -> Bool {
        let lowered = status.lowercased()
        return status == "Failed" || lowered.hasPrefix("failed") || lowered.contains("failed")
    }

    static func isStartMarker(_ status: String, for job: KlyxJob) -> Bool {
        let lowered = status.lowercased()
        switch job {
        case .download: return lowered.contains("download")
        case .sign: return lowered.contains("sign")
        case .install: return lowered.contains("install") || lowered.contains("hand")
        case .renewal: return lowered.contains("renew")
        case .pairing: return lowered.contains("pair")
        }
    }
}

private extension KlyxJob {
    /// Download/sign/install map onto the pipeline; renewal and pairing don't.
    var mapsToPipeline: Bool {
        switch self {
        case .download, .sign, .install: return true
        case .renewal, .pairing: return false
        }
    }
}
