//
//  KeptOriginalsSettingsView.swift
//  KlyxSign/Features/Settings
//
//  Storage settings, usage meter, pinning controls, and "Clear Kept Originals"
//  action for the Keep-Original IPA cache (`KeptOriginalsPort`).
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct KeptOriginalsSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var confirmingClear = false

    private var summary: KeptOriginalsUsageSummary {
        deps.keptOriginals.usageSummary()
    }

    private var entries: [KeptOriginalEntry] {
        deps.keptOriginals.entries()
    }

    var body: some View {
        Form {
            usageSection
            configurationSection
            cachedItemsSection
            clearSection
        }
        .navigationTitle("Kept Originals")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Clear all cached original IPAs?",
            isPresented: $confirmingClear,
            titleVisibility: .visible
        ) {
            Button("Clear Kept Originals", role: .destructive) {
                deps.keptOriginals.clearKeptOriginals()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes all cached original IPAs from keptOriginals/ (including pinned items). Installed apps and saved signing recipes are kept, and you will be prompted to pick an IPA if you refresh later.")
        }
    }

    private var usageSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Storage Usage", systemImage: "internaldrive")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text("\(summary.formattedUsed) of \(summary.formattedCap)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: summary.usageFraction)
                    .tint(meterTint)

                HStack(spacing: 12) {
                    Text("\(summary.itemCount) original IPA(s)")
                    if summary.pinnedCount > 0 {
                        Text("·")
                        Text("\(summary.pinnedCount) pinned")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        } footer: {
            Text("When enabled, KlyxSign stores an immutable SHA-256-verified copy of each imported IPA so 1-Tap In-Place Refresh can re-sign apps without re-importing. Oldest unpinned items are evicted automatically when the cap is reached.")
        }
    }

    private var configurationSection: some View {
        Section("Cache configuration") {
            Toggle(
                "Keep Original IPAs",
                isOn: Binding(
                    get: { deps.keptOriginals.keepOriginalIPAs },
                    set: { deps.keptOriginals.keepOriginalIPAs = $0 }
                )
            )

            Picker(
                "Storage Cap",
                selection: Binding(
                    get: { currentCapPickerSelection },
                    set: { deps.keptOriginals.keptOriginalsStorageCapBytes = $0 }
                )
            ) {
                ForEach(availableCapOptions, id: \.self) { bytes in
                    Text(KeptOriginalsSettings.formatBytes(bytes))
                        .tag(bytes)
                }
            }
        }
    }

    @ViewBuilder
    private var cachedItemsSection: some View {
        Section("Cached original IPAs") {
            if entries.isEmpty {
                Text("No original IPAs are currently cached.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    KeptOriginalRow(entry: entry) {
                        deps.keptOriginals.setPinned(!entry.isPinned, id: entry.id)
                    }
                }
            }
        }
    }

    private var clearSection: some View {
        Section {
            Button(role: .destructive) {
                confirmingClear = true
            } label: {
                Label("Clear Kept Originals", systemImage: "trash")
            }
            .disabled(entries.isEmpty)
        }
    }

    private var meterTint: Color {
        if summary.usageFraction >= 0.9 {
            return SemanticColor.critical.color
        }
        if summary.usageFraction >= 0.75 {
            return SemanticColor.warning.color
        }
        return SemanticColor.positive.color
    }

    private var availableCapOptions: [Int64] {
        let current = deps.keptOriginals.keptOriginalsStorageCapBytes
        if KeptOriginalsSettings.capPresets.contains(current) {
            return KeptOriginalsSettings.capPresets
        }
        return (KeptOriginalsSettings.capPresets + [current]).sorted()
    }

    private var currentCapPickerSelection: Int64 {
        deps.keptOriginals.keptOriginalsStorageCapBytes
    }
}

private struct KeptOriginalRow: View {
    let entry: KeptOriginalEntry
    let onTogglePin: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.displayName)
                        .font(.subheadline.weight(.medium))
                        .lineLimit(1)
                    if !entry.version.isEmpty {
                        Text("v\(entry.version)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
                Text("\(entry.bundleID) · \(entry.formattedSize) · \(String(entry.sha256Hex.prefix(8)))")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button(action: onTogglePin) {
                Label(
                    entry.isPinned ? "Pinned" : "Pin",
                    systemImage: entry.isPinned ? "pin.fill" : "pin"
                )
                .labelStyle(.iconOnly)
                .foregroundStyle(entry.isPinned ? Color.accentColor : .secondary)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }
}
