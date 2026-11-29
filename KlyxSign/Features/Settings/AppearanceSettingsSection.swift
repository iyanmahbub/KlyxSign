//
//  AppearanceSettingsSection.swift
//  KlyxSign/Features/Settings
//
//  User-facing controls for KlyxSign's seven themes, six accents, and haptics.
//  The feature sends typed changes through AppearancePort and FeedbackPort only.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct AppearanceSettingsSection: View {
    @EnvironmentObject private var deps: DependencyContainer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var accentSelection

    var body: some View {
        Section {
            Picker("Visual style", selection: Binding(
                get: { deps.appearance.settings.theme },
                set: { theme in
                    deps.feedback.selection()
                    deps.appearance.setTheme(theme)
                }
            )) {
                ForEach(KlyxTheme.allCases) { theme in
                    HStack(spacing: 9) {
                        Circle()
                            .fill(KlyxThemeStyle.swatchColor(for: theme))
                            .frame(width: 16, height: 16)
                            .overlay(Circle().stroke(.secondary.opacity(0.35), lineWidth: 0.7))
                        Text(theme.title)
                    }
                    .tag(theme)
                }
            }
            .pickerStyle(.menu)
            .accessibilityHint("Choose one of seven distinct KlyxSign themes.")

            VStack(alignment: .leading, spacing: 10) {
                Text("Accent color")
                    .font(.subheadline.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(KlyxAccentPreset.allCases) { accent in
                            accentButton(accent)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 2)
                }
                .accessibilityLabel("Accent color choices")
            }
            .padding(.vertical, 4)

            Toggle("Haptic feedback", isOn: Binding(
                get: { deps.appearance.settings.hapticsEnabled },
                set: { deps.appearance.setHapticsEnabled($0) }
            ))

            Text("Your visual style and accent choices are saved on this device. Haptics respect this switch and Reduce Motion.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Appearance & Feedback")
        }
    }

    private func accentButton(_ accent: KlyxAccentPreset) -> some View {
        let selected = deps.appearance.settings.accent == accent
        return Button {
            if reduceMotion {
                deps.appearance.setAccent(accent)
            } else {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                    deps.appearance.setAccent(accent)
                }
            }
            deps.feedback.selection()
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle()
                        .fill(KlyxThemeStyle.accentColor(for: accent))
                        .frame(width: 34, height: 34)
                    if selected {
                        Circle()
                            .stroke(Color.primary, lineWidth: 2)
                            .padding(-4)
                            .matchedGeometryEffect(id: "selectedAccentRing", in: accentSelection)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .shadow(radius: 1)
                    }
                }
                Text(accent.title)
                    .font(.caption2)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 68, minHeight: 28, alignment: .top)
            }
            .frame(minWidth: 64)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(accent.title) accent")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(selected ? "Currently selected." : "Double-tap to apply this accent.")
    }
}
