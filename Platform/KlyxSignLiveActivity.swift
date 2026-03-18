//
//  KlyxSignLiveActivity.swift
//  KlyxSignLiveActivity
//
//  Lock Screen banner + Dynamic Island presentations.
//
//  Why the extension exists at all: a Live Activity must be declared by a widget
//  extension whose bundle is installed alongside the app. Keeping it here means the
//  app's entitlements do not grow a `com.apple.developer.usernotifications.*` or
//  ActivityKit-specific capability, and the extension only ever receives the small
//  `ContentState` above — it has no route to the keychain, the signer, or the guest
//  containers, even though it shares the app group for future use.
//

import ActivityKit
import KlyxDesignSystem
import SwiftUI
import WidgetKit

@main
struct KlyxSignLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        if #available(iOS 16.1, *) {
            KlyxSignLiveActivity()
        }
    }
}

@available(iOS 16.1, *)
struct KlyxSignLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: KlyxJobAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.65))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: icon(for: context.attributes.kind))
                        .font(.title3)
                        .foregroundStyle(KlyxTokens.Brand.accent)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(context.attributes.kind.label)
                            .font(.caption.weight(.semibold))
                        if let code = context.state.pairingCode {
                            Text(code)
                                .font(.title3.weight(.bold).monospacedDigit())
                                .tracking(3)
                                .accessibilityLabel("Pairing code \(code)")
                        } else {
                            Text(context.state.subject)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text(context.state.status)
                                .font(.caption2)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text(percentText(context.state.progress))
                                .font(.caption2.monospacedDigit())
                        }
                        ProgressView(value: context.state.progress ?? 0)
                            .tint(KlyxTokens.Brand.accent)
                    }
                }
            } compactLeading: {
                Image(systemName: icon(for: context.attributes.kind))
                    .foregroundStyle(KlyxTokens.Brand.accent)
            } compactTrailing: {
                Text(context.state.pairingCode ?? percentText(context.state.progress))
                    .font(.caption2.monospacedDigit())
                    .accessibilityLabel(context.state.pairingCode.map { "Pairing code \($0)" } ?? "Progress \(percentText(context.state.progress))")
            } minimal: {
                Image(systemName: icon(for: context.attributes.kind))
                    .foregroundStyle(KlyxTokens.Brand.accent)
            }
        }
    }

    private func icon(for kind: KlyxJobKind) -> String {
        switch kind {
        case .download: return "arrow.down.circle"
        case .sign: return "signature"
        case .install: return "square.and.arrow.down"
        case .renewal: return "checkmark.seal"
        case .pairing: return "iphone.and.arrow.forward"
        }
    }

    private func percentText(_ progress: Double?) -> String {
        guard let progress else { return "…" }
        return "\(Int(progress * 100))%"
    }
}

@available(iOS 16.1, *)
private struct LockScreenView: View {
    let context: ActivityViewContext<KlyxJobAttributes>

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: icon(for: context.attributes.kind))
                    .foregroundStyle(KlyxTokens.Brand.accent)
                Text(context.attributes.kind.label)
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if let progress = context.state.progress {
                    Text("\(Int(progress * 100))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let code = context.state.pairingCode {
                HStack(alignment: .firstTextBaseline) {
                    Text("Pairing PIN")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(code)
                        .font(.system(size: 30, weight: .bold, design: .rounded).monospacedDigit())
                        .tracking(6)
                        .accessibilityLabel("Pairing code \(code)")
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(context.state.subject)
                    .font(.caption)
                    .lineLimit(1)
            }

            if let progress = context.state.progress {
                ProgressView(value: progress).tint(KlyxTokens.Brand.accent)
            } else {
                ProgressView().tint(KlyxTokens.Brand.accent)
            }

            Text(context.state.status)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func icon(for kind: KlyxJobKind) -> String {
        switch kind {
        case .download: return "arrow.down.circle"
        case .sign: return "signature"
        case .install: return "square.and.arrow.down"
        case .renewal: return "checkmark.seal"
        case .pairing: return "iphone.and.arrow.forward"
        }
    }
}
