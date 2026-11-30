//
//  StageStepper.swift
//  KlyxDesignSystem
//
//  Vertical stepper for the OneView pipeline (Inspect → Sign → Deliver → Verify).
//  Pure presentation: callers pass title/detail/icon and a state per item, so the
//  design system never depends on the pipeline's job model.
//

import SwiftUI

public enum KlyxStageState: Equatable, Sendable {
    case pending
    case active
    case done
    case failed
}

public struct KlyxStageStepItem: Identifiable, Equatable, Sendable {
    public let id: Int
    public let title: String
    public let detail: String
    public let systemImage: String
    public var state: KlyxStageState

    public init(id: Int, title: String, detail: String, systemImage: String, state: KlyxStageState) {
        self.id = id
        self.title = title
        self.detail = detail
        self.systemImage = systemImage
        self.state = state
    }
}

public struct KlyxStageStepper: View {
    public let items: [KlyxStageStepItem]

    public init(items: [KlyxStageStepItem]) {
        self.items = items
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                stageRow(item)
                if item.id != items.last?.id {
                    connector(after: item)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func stageRow(_ item: KlyxStageStepItem) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle()
                    .fill(fill(for: item.state))
                    .frame(width: 30, height: 30)
                if item.state == .active {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 30, height: 30)
                }
                icon(for: item.state, item: item)
            }
            .animation(.easeInOut(duration: 0.25), value: item.state)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(item.state == .pending ? .secondary : .primary)
                Text(item.detail)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            stateBadge(item.state)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(item.title): \(accessibilityState(item.state))")
    }

    private func connector(after item: KlyxStageStepItem) -> some View {
        Rectangle()
            .fill(item.state == .done ? Color.accentColor.opacity(0.8) : Color(.separator).opacity(0.6))
            .frame(width: 2)
            .frame(height: 18)
            .padding(.leading, 14)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func icon(for state: KlyxStageState, item: KlyxStageStepItem) -> some View {
        switch state {
        case .pending:
            Image(systemName: item.systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
        case .active:
            ProgressView()
                .controlSize(.mini)
                .tint(.white)
        case .done:
            Image(systemName: "checkmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
        case .failed:
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white)
        }
    }

    private func fill(for state: KlyxStageState) -> Color {
        switch state {
        case .pending: return Color(.tertiarySystemFill)
        case .active: return Color.accentColor
        case .done: return .green
        case .failed: return .red
        }
    }

    @ViewBuilder
    private func stateBadge(_ state: KlyxStageState) -> some View {
        switch state {
        case .pending:
            EmptyView()
        case .active:
            Text("RUNNING")
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .foregroundStyle(Color.accentColor)
        case .done:
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
                .font(.caption)
        case .failed:
            Text("FAILED")
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .foregroundStyle(.red)
        }
    }

    private func accessibilityState(_ state: KlyxStageState) -> String {
        switch state {
        case .pending: return "pending"
        case .active: return "running"
        case .done: return "done"
        case .failed: return "failed"
        }
    }
}
