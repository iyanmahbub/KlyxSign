//
//  SignedLibraryScreen.swift
//  KlyxSign/Features/Library
//
//  Signed apps list with live OCSP Trust Status Pills, Expiry Countdown Pills,
//  1-Tap In-Place Refresh ("Refresh Now"), "Refresh All Expiring" batch action,
//  and missing-original IPA picker fallback.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SignedLibraryView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var missingPrompt: MissingOriginalPrompt?
    @State private var statusBanner: String?
    @State private var error: String?

    private var signed: [SignedAppSummary] { deps.library.apps() }

    private var expiringApps: [SignedAppSummary] {
        signed.filter { $0.isExpiringOrUntrusted(withinHours: 7 * 24) }
    }

    var body: some View {
        // No NavigationStack of its own: the parent navigation stack owns the bar.
        Group {
                if signed.isEmpty {
                    emptyStateView
                } else {
                    signedListView
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !signed.isEmpty {
                        Button {
                            Task { await runBatchRefresh() }
                        } label: {
                            Label("Refresh All Expiring", systemImage: "arrow.clockwise.circle")
                        }
                        .disabled(deps.appRefresh.isRefreshing || expiringApps.isEmpty)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        deps.screens.libraryScreen()
                            .navigationTitle("Signer library")
                    } label: {
                        Label("Signer", systemImage: "signature")
                    }
                }
            }
            .task {
                await deps.certificateTrust.refreshIfNeeded()
            }
        .sheet(item: $missingPrompt) { prompt in
            MissingOriginalPromptSheet(prompt: prompt) { pickedURL in
                missingPrompt = nil
                Task {
                    await refreshWithSuppliedIPA(appID: prompt.appID, url: pickedURL)
                }
            }
            .environmentObject(deps)
        }
        .alert("Library action failed",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    @ViewBuilder
    private var emptyStateView: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label("Nothing signed yet", systemImage: "checkmark.seal")
            } description: {
                Text("Apps you sign appear here with live revocation trust, expiry countdowns, and 1-tap refresh.")
            }
        } else {
            VStack(spacing: 8) {
                Label("Nothing signed yet", systemImage: "checkmark.seal")
                Text("Apps you sign appear here with live revocation trust, expiry countdowns, and 1-tap refresh.")
            }
            .padding()
        }
    }

    private var signedListView: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            List {
                batchRefreshSection
                if let statusBanner {
                    Section {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(SemanticColor.positive.color)
                            Text(statusBanner)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                self.statusBanner = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                Section("Signed apps") {
                    ForEach(signed) { app in
                        SignedAppCardRow(
                            app: app,
                            now: timeline.date,
                            isRefreshingThisApp: deps.appRefresh.refreshingAppID == app.id,
                            isAnyRefreshRunning: deps.appRefresh.isRefreshing,
                            onRefresh: {
                                Task { await refreshSingle(app) }
                            },
                            onLaunchSafeMode: {
                                Task { await launchSignedAppWithoutTweaks(app) }
                            }
                        )
                        .swipeActions {
                            Button(role: .destructive) { remove(app) } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private var batchRefreshSection: some View {
        Section {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(expiringApps.isEmpty
                         ? "All signed apps are currently healthy"
                         : "\(expiringApps.count) signed app(s) expiring or untrusted")
                        .font(.subheadline.weight(.semibold))
                    Text("Re-signs in place using Kept Originals, saved overrides, tweaks, and your active identity.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button {
                    Task { await runBatchRefresh() }
                } label: {
                    if deps.appRefresh.isRefreshing && deps.appRefresh.refreshingAppID == nil {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("Refresh All Expiring")
                            .font(.caption.weight(.semibold))
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(deps.appRefresh.isRefreshing || expiringApps.isEmpty)
            }
            .padding(.vertical, 2)
        }
    }

    private func refreshSingle(_ app: SignedAppSummary) async {
        statusBanner = nil
        do {
            let result = try await deps.appRefresh.refreshSignedApp(appID: app.id)
            statusBanner = "Refreshed \(result.displayName) (\(result.targetMode.title))."
        } catch let refreshErr as AppRefreshError where refreshErr.needsIPAPick {
            missingPrompt = MissingOriginalPrompt(
                appID: app.id,
                appName: app.name,
                bundleID: app.bundleID,
                reason: refreshErr.localizedDescription
            )
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func refreshWithSuppliedIPA(appID: String, url: URL) async {
        do {
            let result = try await deps.appRefresh.refreshSignedApp(appID: appID, suppliedIPA: url)
            statusBanner = "Refreshed \(result.displayName) with selected IPA."
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func runBatchRefresh() async {
        statusBanner = nil
        let report = await deps.appRefresh.refreshAllExpiring()
        statusBanner = report.summary
        if let firstMissingName = report.missingOriginals.first,
           let target = signed.first(where: { $0.name == firstMissingName }) {
            missingPrompt = MissingOriginalPrompt(
                appID: target.id,
                appName: target.name,
                bundleID: target.bundleID,
                reason: "The cached original IPA for \(target.name) was missing or evicted. Pick the original IPA to finish refreshing it."
            )
        }
    }

    private func remove(_ app: SignedAppSummary) {
        do {
            try deps.library.remove(app.id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func launchSignedAppWithoutTweaks(_ app: SignedAppSummary) async {
        statusBanner = nil
        if app.isContainerApp,
           let guest = deps.containers.guests().first(where: { $0.bundleID == app.bundleID }) {
            do {
                try await deps.containers.launchWithoutTweaks(guest.id)
                statusBanner = "Launching \(app.name) without tweaks."
            } catch {
                self.error = error.localizedDescription
            }
            return
        }

        deps.tweakCrashGuard.armSafeLaunchWithoutTweaks(for: app.id)
        await refreshSingle(app)
    }
}

private struct SignedAppCardRow: View {
    let app: SignedAppSummary
    let now: Date
    let isRefreshingThisApp: Bool
    let isAnyRefreshRunning: Bool
    let onRefresh: () -> Void
    let onLaunchSafeMode: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.name)
                            .font(.body.weight(.semibold))
                            .lineLimit(1)
                        if !app.version.isEmpty {
                            Text("v\(app.version)")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }

                    Text(app.bundleID)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer(minLength: 8)

                Button(action: onRefresh) {
                    if isRefreshingThisApp {
                        HStack(spacing: 5) {
                            ProgressView().controlSize(.mini)
                            Text("Refreshing…")
                        }
                    } else {
                        Label("Refresh Now", systemImage: "arrow.clockwise")
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isAnyRefreshRunning)
            }

            HStack(spacing: 6) {
                TrustStatusPill(status: app.trustStatus)

                if let expiresAt = app.expiresAt {
                    ExpiryCountdownPill(expiresAt: expiresAt, now: now)
                }

                StatusPill(
                    title: app.hasKeptOriginal ? "Original Cached" : "Original Needed",
                    systemImage: app.hasKeptOriginal ? "internaldrive.fill" : "doc.badge.plus",
                    tint: app.hasKeptOriginal ? .neutral : .warning
                )

                if app.tweakSafeModeEnabled {
                    StatusPill(
                        title: "Safe Mode Available",
                        systemImage: "exclamationmark.shield.fill",
                        tint: .warning
                    )
                }
            }

            if app.tweakSafeModeEnabled && !app.tweaks.isEmpty {
                Button(action: onLaunchSafeMode) {
                    Label(
                        "Safe Mode Available — Launch Without Tweaks",
                        systemImage: "shield.lefthalf.filled"
                    )
                    .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(SemanticColor.warning.color)
                .controlSize(.small)
                .disabled(isAnyRefreshRunning)
            }

            metadataFooter
        }
        .padding(.vertical, 4)
    }

    private var metadataFooter: some View {
        HStack(spacing: 6) {
            Text(app.isContainerApp ? "Container" : "Home Screen")
            if !app.certificateName.isEmpty {
                Text("·")
                Text(app.certificateName)
                    .lineLimit(1)
            }
            if !app.overrides.isEmpty {
                Text("·")
                Text("Overrides saved")
            }
            if !app.tweaks.isEmpty {
                Text("·")
                Text("\(app.tweaks.count) tweak(s)")
            }
            if let signedAt = app.signedAt {
                Spacer(minLength: 4)
                Text(signedAt.formatted(date: .abbreviated, time: .omitted))
            }
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
}

private struct MissingOriginalPrompt: Identifiable {
    let id = UUID()
    let appID: String
    let appName: String
    let bundleID: String
    let reason: String
}

private struct MissingOriginalPromptSheet: View {
    let prompt: MissingOriginalPrompt
    let onPicked: (URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var deps: DependencyContainer

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("App", value: prompt.appName)
                    LabeledContent("Expected Bundle ID", value: prompt.bundleID)
                    Text(prompt.reason)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } header: {
                    Text("Original IPA required")
                }

                Section {
                    deps.screens.ipaFilePicker(onPicked: onPicked)
                } footer: {
                    Text("Once selected, KlyxSign verifies the bundle ID, caches an immutable copy if Keep Originals is enabled, and completes your in-place refresh.")
                }
            }
            .navigationTitle("Select Original IPA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
