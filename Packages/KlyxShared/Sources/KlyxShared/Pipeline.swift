//
//  Pipeline.swift
//  KlyxShared
//
//  The OneView signing pipeline contract: the four stages, the per-stage state,
//  and the event log entries the mini-player and the pipeline sheet render.
//  Pure value types — the App-layer `JobPipelineCenter` implements
//  `PipelineProgressPort` over these.
//

import Foundation

/// The four stages of the unified OneView pipeline.
public enum PipelineStage: Int, CaseIterable, Identifiable, Sendable {
    case inspect, sign, deliver, verify

    public var id: Int { rawValue }

    public var title: String {
        switch self {
        case .inspect: return "Inspect"
        case .sign: return "Sign"
        case .deliver: return "Deliver"
        case .verify: return "Verify"
        }
    }

    public var systemImage: String {
        switch self {
        case .inspect: return "magnifyingglass.circle"
        case .sign: return "signature"
        case .deliver: return "paperplane.fill"
        case .verify: return "checkmark.seal.fill"
        }
    }

    public var detail: String {
        switch self {
        case .inspect: return "Binary, entitlements, profile"
        case .sign: return "Nested code, then the app"
        case .deliver: return "OTA prompt or paired device"
        case .verify: return "Handed off to iOS"
        }
    }
}

/// State of one stage in the stepper.
public enum PipelineStageState: Equatable, Sendable {
    case pending, active, done, failed
}

/// One ordered entry in the pipeline log. `stage` is nil for maintenance
/// workloads (renewal, pairing) that do not map onto the signing pipeline.
public struct PipelineEvent: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let at: Date
    public let stage: PipelineStage?
    public let message: String

    public init(id: UUID = UUID(), at: Date = Date(), stage: PipelineStage?, message: String) {
        self.id = id
        self.at = at
        self.stage = stage
        self.message = message
    }
}

/// What the last funnelled job represented, for the handoff card.
public enum PipelineRunOutcome: Equatable, Sendable {
    case finished(message: String)
    case failed(message: String)
}
