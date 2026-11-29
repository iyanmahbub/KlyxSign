//
//  GuestAppDetailSheet.swift
//  KlyxSign/Features/Containers
//
//  Per-guest container row, Tweak Safe-Mode banners, and Guest App Detail sheet
//  exposing **Export App Data** (`.klyxappbackup`), **Restore App Data**,
//  one-shot **Safe Mode Available — Launch Without Tweaks**, and individual
//  `.dylib` tweak toggles.
//
//  Strict boundary: imports `Foundation` and `SwiftUI` only.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

// MARK: - Guest Row & Detail Sheet (Export / Restore App Data + Tweak Safe Mode)

struct GuestContainerRow: View {
    let guest: GuestAppSummary
    let onLaunch: () -> Void
    let onLaunchSafe: () -> Void
    let onOpenDetails: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button(action: onOpenDetails) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(guest.displayName)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if !guest.version.isEmpty {
                                Text("v\(guest.version)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Text(guest.bundleID)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .buttonStyle(.plain)

                Spacer(minLength: 8)

                Button(action: onOpenDetails) {
                    Image(systemName: "info.circle")
                        .font(.body)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Guest Details & Backup")

                Button(action: onLaunch) {
                    Label(guest.isRunning ? "Running" : "Launch", systemImage: "play.fill")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(guest.isRunning)
            }

            HStack(spacing: 6) {
                StatusPill(
                    title: guest.tweaksEnabled ? "Tweaks Armed" : "Tweaks Off",
                    systemImage: guest.tweaksEnabled ? "wand.and.stars" : "shield",
                    tint: guest.tweaksEnabled ? .neutral : .warning
                )
                if guest.tweakSafeModeEnabled {
                    StatusPill(
                        title: "Safe Mode Available",
                        systemImage: "exclamationmark.shield.fill",
                        tint: .warning
                    )
                }
                if !guest.configuredTweaks.isEmpty {
                    Text("\(guest.configuredTweaks.count) tweak file(s)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if guest.tweakSafeModeEnabled {
                Button(action: onLaunchSafe) {
                    Label(
                        "Safe Mode Available — Launch Without Tweaks",
                        systemImage: "shield.lefthalf.filled"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(SemanticColor.warning.color)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 4)
    }
}

struct GuestAppDetailSheet: View {
    let guestID: String
    let fallbackGuest: GuestAppSummary

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer

    @State private var exportedBackupURL: URL?
    @State private var restoreReport: GuestSandboxRestoreReport?
    @State private var statusBanner: String?
    @State private var errorMessage: String?

    private var guest: GuestAppSummary {
        deps.containers.guests().first { $0.id == guestID } ?? fallbackGuest
    }

    var body: some View {
        NavigationStack {
            Form {
                overviewSection
                safeModeSection
                sandboxBackupSection
                tweaksSection
            }
            .navigationTitle(guest.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert(
                "Guest action failed",
                isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
            ) {
                Button("OK", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private var overviewSection: some View {
        Section("Guest Container") {
            LabeledContent("Name", value: guest.displayName)
            LabeledContent("Bundle ID", value: guest.bundleID)
            if !guest.version.isEmpty {
                LabeledContent("Version", value: guest.version)
            }
            LabeledContent("Container ID", value: guest.id)

            Button {
                Task {
                    do {
                        try await deps.containers.launch(guest.id)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                Label("Launch Guest App", systemImage: "play.circle.fill")
            }
            .disabled(guest.isRunning || deps.guestContainers.isWorking)
        }
    }

    @ViewBuilder
    private var safeModeSection: some View {
        Section {
            if guest.tweakSafeModeEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Label(
                        "Safe Mode Available — Launch Without Tweaks",
                        systemImage: "exclamationmark.shield.fill"
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(SemanticColor.warning.color)

                    Text("Rapid consecutive crashes (\(guest.consecutiveRapidCrashCount)x under 5s) were detected while tweaks were armed. Launching without tweaks skips injection for one run while keeping your tweaks configured below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }

            Button {
                Task {
                    do {
                        try await deps.containers.launchWithoutTweaks(guest.id)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                Label(
                    "Safe Mode Available — Launch Without Tweaks",
                    systemImage: "shield.lefthalf.filled"
                )
            }
            .disabled(guest.isRunning || deps.guestContainers.isWorking)

            if guest.tweakSafeModeEnabled || guest.consecutiveRapidCrashCount > 0 {
                Button("Reset Crash-Loop Counter") {
                    deps.tweakCrashGuard.clearCrashLoop(for: guest.id)
                    statusBanner = "Cleared rapid-crash Safe Mode flag for \(guest.displayName)."
                }
            }
        } header: {
            Text("Tweak Safe-Mode Crash Guard")
        }
    }

    private var sandboxBackupSection: some View {
        Section {
            Button {
                Task { await runExport() }
            } label: {
                HStack {
                    Label("Export App Data", systemImage: "square.and.arrow.up.on.square")
                    Spacer()
                    if deps.guestContainers.isWorking {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .disabled(deps.guestContainers.isWorking)

            if let exportedBackupURL {
                ShareLink(item: exportedBackupURL) {
                    Label(
                        "Share \(exportedBackupURL.lastPathComponent)",
                        systemImage: "square.and.arrow.up"
                    )
                }
            }

            deps.screens.sandboxBackupFilePicker { archiveURL in
                do {
                    let stagedURL = try deps.containers.stageUniqueIncomingFile(from: archiveURL)
                    Task { await runRestore(from: stagedURL) }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            .disabled(deps.guestContainers.isWorking)

            if let restoreReport {
                Text("Restored \(restoreReport.restoredFileCount) file(s) (\(restoreReport.formattedBytes)) from backup created \(restoreReport.backupTimestamp.formatted(date: .abbreviated, time: .shortened)).")
                    .font(.caption)
                    .foregroundStyle(SemanticColor.positive.color)
            } else if let statusBanner {
                Text(statusBanner)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Sandbox Backup & Restore (.klyxappbackup)")
        } footer: {
            Text("Exports Documents/ and Library/ (excluding ephemeral Caches/ and tmp/) with a SHA-256 verified backup-manifest.json. Restoring verifies bundle ID compatibility and every file checksum before replacing sandbox data.")
        }
    }

    private var tweaksSection: some View {
        Section("Tweaks Configuration") {
            Toggle(
                "Enable Tweak Injection",
                isOn: Binding(
                    get: { guest.tweaksEnabled },
                    set: { deps.containers.setTweaksEnabled($0, for: guest.id) }
                )
            )

            if guest.configuredTweaks.isEmpty {
                Text("No per-app `.dylib` or `.deb` tweaks found in this guest's tweak folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(guest.configuredTweaks, id: \.self) { item in
                    let isDisabled = item.lowercased().hasSuffix(".disabled")
                    let cleanName = isDisabled
                        ? String(item.dropLast(".disabled".count))
                        : item
                    Toggle(
                        cleanName,
                        isOn: Binding(
                            get: { !isDisabled },
                            set: { enabled in
                                deps.containers.setIndividualTweakEnabled(
                                    enabled,
                                    tweakName: cleanName,
                                    for: guest.id
                                )
                            }
                        )
                    )
                    .font(.callout.monospaced())
                }
            }
        }
    }

    private func runExport() async {
        restoreReport = nil
        do {
            let archive = try await deps.guestContainers.exportGuestSandbox(guestID: guest.id)
            exportedBackupURL = archive
            statusBanner = "Exported \(archive.lastPathComponent)."
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runRestore(from url: URL) async {
        defer { deps.containers.discardStagedFile(url) }
        do {
            let report = try await deps.guestContainers.restoreGuestSandbox(
                archiveURL: url,
                toGuestID: guest.id
            )
            restoreReport = report
            statusBanner = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Banners

struct SafeModeBanner: View {
    let guestName: String?
    let onDisable: () -> Void
    let onKeepOff: () -> Void

    var body: some View {
        InlineBanner(systemImage: "exclamationmark.shield.fill",
                     title: "Safe Mode Active — Tweaks Disabled",
                     detail: detail,
                     tint: .warning) {
            VStack(spacing: 6) {
                Button("Enable", action: onDisable)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Turns tweak injection back on for the next launch.")
                Button("Keep off", action: onKeepOff)
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityHint("Leaves tweaks disabled and hides this banner.")
            }
        }
    }

    private var detail: String {
        if let guestName {
            return "\(guestName) did not finish launching last time. It will run without "
                + "tweaks so you can open it and remove the faulty one."
        }
        return "The next launch runs without tweaks. Turn them back on once you have "
            + "removed the faulty one."
    }
}

struct TweakCrashSafeModeBanner: View {
    let record: TweakCrashGuardRecord
    let onLaunchWithoutTweaks: () -> Void
    let onInspectTweaks: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        InlineBanner(
            systemImage: "bolt.trianglebadge.exclamationmark.fill",
            title: record.promptTitle,
            detail: record.promptMessage,
            tint: .warning
        ) {
            VStack(alignment: .trailing, spacing: 6) {
                Button("Launch Safe", action: onLaunchWithoutTweaks)
                    .buttonStyle(.borderedProminent)
                    .tint(SemanticColor.warning.color)
                    .controlSize(.small)
                HStack(spacing: 8) {
                    Button("Tweaks", action: onInspectTweaks)
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.plain)
                    Button("Clear", action: onDismiss)
                        .font(.caption2)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
