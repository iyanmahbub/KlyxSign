//
//  UnifiedSettingsSections.swift
//  KlyxSign/Features/Settings
//
//  The non-vendored settings screens for the unified 6-section layout:
//    * CertificateMirrorView  — Guest Certificate Mirror (status + engine sync)
//    * SigningRulesView       — IPA & Signing Rules (route picker, strip seeds,
//                               Safe Mode Guard, post-install cleanup)
//    * AppearanceSettingsView — Appearance & Experience (7 themes, accents,
//                               launch tab, tab order/icon-only, experience switches)
//
//  Everything writes through ports: `CertificatePort`, `SigningRulesPort`,
//  `AppearancePort`. No vendored engine types are named.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

// MARK: - Guest Certificate Mirror

struct CertificateMirrorView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var syncing = false
    @State private var note: String?
    @State private var error: String?

    private var selected: CertificateSummary? {
        deps.certificates.certificates().first(where: \.isSelected) ?? deps.certificates.certificates().first
    }

    private var mirrored: Bool {
        deps.certificates.certificates().contains(where: \.isMirroredToEngines)
    }

    var body: some View {
        Form {
            Section {
                if let cert = selected {
                    LabeledContent("Identity", value: cert.nickname)
                    LabeledContent("Team", value: cert.teamName.isEmpty ? "—" : cert.teamName)
                    if let expires = cert.expiresAt {
                        LabeledContent("Expires", value: expires.formatted(date: .abbreviated, time: .omitted))
                    }
                    LabeledContent("Days left", value: cert.daysLeft.map(String.init) ?? "—")
                } else {
                    Label("No signing identity yet. Import a .p12 or enroll with an Apple Account first.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Selected identity")
            }

            Section {
                HStack(alignment: .center, spacing: 12) {
                    Image(systemName: mirrored ? "checkmark.seal.fill" : "xmark.seal")
                        .font(.title2)
                        .foregroundStyle(mirrored ? SemanticColor.positive.color : SemanticColor.warning.color)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mirrored ? "Mirrored to guest runtime" : "Not mirrored yet")
                            .font(.subheadline.weight(.semibold))
                        Text(mirrored
                             ? "The KlyxSubstrate guest runtime can sign with this identity."
                             : "Guests launch unsigned until this identity is mirrored.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 4)

                Button {
                    Task { await syncNow() }
                } label: {
                    Label(syncing ? "Syncing…" : "Sync to guest runtime", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(syncing || selected == nil)

                if let note {
                    Label(note, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(SemanticColor.positive.color)
                        .font(.caption)
                }
            } header: {
                Text("Guest Certificate Mirror")
            } footer: {
                Text("Mirroring copies signing metadata into the shared app group the guest runtime reads. The private key never leaves the signing engine.")
            }
        }
        .navigationTitle("Guest Certificate Mirror")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Couldn’t sync", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func syncNow() async {
        syncing = true
        defer { syncing = false }
        note = nil
        if deps.certificates.syncToEngines() {
            note = "Identity mirrored."
        } else {
            error = "The guest runtime did not accept the mirror. Check that a signing identity is selected."
        }
    }
}

// MARK: - Signing rules

struct SigningRulesView: View {
    @EnvironmentObject private var deps: DependencyContainer

    private var selection: Binding<KlyxDefaultRoute> {
        Binding(get: { deps.signingRules.rules.defaultRoute },
                set: { value in
                    var rules = deps.signingRules.rules
                    rules.defaultRoute = value
                    deps.signingRules.update(rules)
                })
    }

    var body: some View {
        Form {
            Section {
                Picker("Default route", selection: selection) {
                    ForEach(KlyxDefaultRoute.allCases) { route in
                        Label(route.title, systemImage: route.systemImage).tag(route)
                    }
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .labelsHidden()
                .frame(minHeight: 48)
                .padding(.vertical, 2)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(KlyxDefaultRoute.allCases) { route in
                        if route == selection.wrappedValue {
                            Text(route.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } header: {
                Text("Smart Route")
            } footer: {
                Text("How an imported IPA should be treated by default. The per-attempt review sheet can still override every choice.")
            }

            Section {
                Toggle("Strip Watch app", isOn: stripBinding(\.stripWatchDefault))
                Toggle("Strip app extensions", isOn: stripBinding(\.stripExtensionsDefault))
                Toggle("Strip App Groups", isOn: stripBinding(\.stripAppGroupsDefault))
            } header: {
                Text("Defaults — working copy")
            } footer: {
                Text("Seeded into the per-attempt overrides when the review sheet opens. Widgets, the Watch companion and shared-container sync will not be signed.")
            }

            Section {
                Toggle("Safe Mode Guard", isOn: stripBinding(\.safeModeGuard))
                Toggle("Delete staged IPA after install", isOn: stripBinding(\.deleteStagedAfterInstall))
            } header: {
                Text("Safety & cleanup")
            } footer: {
                Text("Safe Mode Guard bypasses all tweak injection at launch for guests that crash-loop. The staged-IPA cleanup removes the working copy once iOS accepts the install; your imported original stays in Kept Originals when that is enabled.")
            }
        }
        .navigationTitle("IPA & Signing Rules")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func stripBinding(_ keyPath: WritableKeyPath<KlyxSigningRules, Bool>) -> Binding<Bool> {
        Binding(get: { deps.signingRules.rules[keyPath: keyPath] },
                set: { value in
                    var rules = deps.signingRules.rules
                    rules[keyPath: keyPath] = value
                    deps.signingRules.update(rules)
                })
    }
}

// MARK: - Appearance & Experience

struct AppearanceSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var preferences: KlyxAppearancePreferences { deps.appearance.preferences }

    var body: some View {
        Form {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 150 : 80), spacing: 10)],
                          spacing: 12) {
                    ForEach(KlyxThemes.all) { theme in
                        KlyxThemeSwatch(theme: theme,
                                        isSelected: preferences.theme == theme) {
                            update { $0.theme = theme }
                        }
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Themes")
            } footer: {
                Text("System follows the device. Midnight Violet, Graphite, OLED Black and Flare are dark; Paper and Luna are light.")
            }

            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 150 : 80), spacing: 10)],
                          spacing: 12) {
                    ForEach(KlyxAccentPreset.allCases) { preset in
                        Button {
                            update { $0.accent = preset }
                        } label: {
                            VStack(spacing: 6) {
                                Circle()
                                    .fill(preset.color)
                                    .frame(width: 34, height: 34)
                                    .overlay {
                                        if preferences.accent == preset {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.white)
                                        }
                                    }
                                Text(accentName(preset))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.7)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Accent \(accentName(preset))")
                        .accessibilityAddTraits(preferences.accent == preset ? .isSelected : [])
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text("Accent")
            } footer: {
                Text("Klyx Crimson (#F43F5E) is the brand default.")
            }

            Section {
                Picker("Launch tab", selection: launchBinding) {
                    ForEach(KlyxTabID.allCases) { tab in
                        Text(tab.title).tag(tab)
                    }
                }

                Toggle("Icon-only tab bar", isOn: boolBinding(\.iconOnlyTabBar))

                ForEach(preferences.validated().tabOrder) { tab in
                    HStack {
                        Image(systemName: symbol(for: tab))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 26)
                        Text(tab.title)
                        Spacer()
                        Button {
                            move(tab, offset: -1)
                        } label: {
                            Image(systemName: "arrow.up")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(index(of: tab) == 0)
                        .accessibilityLabel("Move \(tab.title) earlier")
                        Button {
                            move(tab, offset: 1)
                        } label: {
                            Image(systemName: "arrow.down")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(index(of: tab) == preferences.validated().tabOrder.count - 1)
                        .accessibilityLabel("Move \(tab.title) later")
                    }
                }

                Picker("Containers + button", selection: plusBinding) {
                    ForEach(KlyxPlusAction.allCases) { action in
                        Label(action.title, systemImage: action.systemImage).tag(action)
                    }
                }
            } header: {
                Text("Tab bar & Containers button")
            } footer: {
                Text("The Containers + button runs its default action on tap; long-press (or use the arrow) to choose a different one each time.")
            }

            Section {
                Toggle("Game Mode", isOn: boolBinding(\.gameMode))
                Toggle("Streamer / redaction mode", isOn: boolBinding(\.streamerRedaction))
                Toggle("Live Activities", isOn: boolBinding(\.liveActivities))
                Toggle("Haptic feedback", isOn: boolBinding(\.haptics))
            } header: {
                Text("Experience")
            } footer: {
                Text("Game Mode keeps the screen awake during long installs. Streamer mode redacts paths and bundle identifiers from logs before they are shared. Live Activities mirrors job progress to the Lock Screen and Dynamic Island.")
            }
        }
        .navigationTitle("Appearance & Experience")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: - Bindings

    private func update(_ change: (inout KlyxAppearancePreferences) -> Void) {
        var copy = preferences
        change(&copy)
        deps.appearance.update(copy.validated())
    }

    private func boolBinding(_ keyPath: WritableKeyPath<KlyxAppearancePreferences, Bool>) -> Binding<Bool> {
        Binding(get: { preferences[keyPath: keyPath] },
                set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private var launchBinding: Binding<KlyxTabID> {
        Binding(get: { preferences.launchTab },
                set: { value in update { $0.launchTab = value } })
    }

    private var plusBinding: Binding<KlyxPlusAction> {
        Binding(get: { preferences.plusAction },
                set: { value in update { $0.plusAction = value } })
    }

    private func index(of tab: KlyxTabID) -> Int {
        preferences.validated().tabOrder.firstIndex(of: tab) ?? 0
    }

    private func move(_ tab: KlyxTabID, offset: Int) {
        guard let newOrder = KlyxAppearancePreferences.move(tab, in: preferences.validated().tabOrder, offset: offset) else { return }
        update { $0.tabOrder = newOrder }
    }

    private func symbol(for tab: KlyxTabID) -> String {
        switch tab {
        case .discover: return "globe"
        case .containers: return "shippingbox.fill"
        case .sources: return "antenna.radiowaves.left.and.right"
        case .settings: return "gearshape.fill"
        }
    }

    private func accentName(_ preset: KlyxAccentPreset) -> String {
        switch preset {
        case .klyxCrimson: return "Crimson"
        case .emberOrange: return "Ember"
        case .solarGold: return "Solar"
        case .mintLeaf: return "Mint"
        case .oceanBlue: return "Ocean"
        case .orchidPurple: return "Orchid"
        case .roseQuartz: return "Rose"
        case .graphiteSteel: return "Steel"
        }
    }
}
