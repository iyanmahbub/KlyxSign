//
//  ContainersView.swift
//  KlyxSign/Features/Containers
//
//  The Containers tab. Everything here talks to `DependencyContainer` and the ports in
//  `Shared/Ports.swift`; nothing in this file names an engine type, `FileManager`,
//  `UserDefaults`, `URLSession`, or `Security`.
//
//  Surfaces:
//   1. Global & per-app Tweak Safe-Mode banners ("Safe Mode Available — Launch Without Tweaks").
//   2. Per-guest detail sheets (`GuestAppDetailSheet`) with **Export App Data**
//      (`.klyxappbackup`), **Restore App Data**, one-shot **Launch Without Tweaks**, and
//      individual `.dylib` tweak toggles.
//   3. Toggle between the host container manager and the vendored container list.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct ContainersView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var showingImportSheet = false
    @State private var showingVendoredList = false
    @State private var selectedGuest: GuestAppSummary?
    @State private var activeSafeModePrompt: TweakCrashGuardRecord?
    @State private var actionError: String?
    @State private var statusNote: String?

    private var guests: [GuestAppSummary] {
        deps.containers.guests()
    }

    private var flaggedCrashRecords: [TweakCrashGuardRecord] {
        deps.tweakCrashGuard.flaggedRecords()
    }

    var body: some View {
        NavigationStack {
            Group {
                if guests.isEmpty {
                    emptyState
                } else if showingVendoredList {
                    deps.screens.containersScreen()
                } else {
                    guestCardsList
                }
            }
            .navigationTitle("Containers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    NavigationLink {
                        SignedLibraryView()
                    } label: {
                        Image(systemName: "checkmark.seal")
                    }
                    .accessibilityLabel("Signed Apps")

                    if !guests.isEmpty {
                        Button {
                            showingVendoredList.toggle()
                        } label: {
                            Label(
                                showingVendoredList ? "Guest Cards" : "Runtime View",
                                systemImage: showingVendoredList ? "rectangle.grid.1x2" : "slider.horizontal.3"
                            )
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showingImportSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Import IPA")
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if deps.safeModePort.isBannerVisible {
                    SafeModeBanner(
                        guestName: deps.safeModePort.faultingGuestName,
                        onDisable: { deps.safeModePort.setActive(false) },
                        onKeepOff: { deps.safeModePort.dismissBanner() }
                    )
                }
                if let flagged = flaggedCrashRecords.first {
                    TweakCrashSafeModeBanner(
                        record: flagged,
                        onLaunchWithoutTweaks: {
                            Task { await launchGuestWithoutTweaks(flagged.appIdentifier) }
                        },
                        onInspectTweaks: {
                            if let match = guests.first(where: {
                                $0.id == flagged.appIdentifier || $0.bundleID == flagged.bundleID
                            }) {
                                selectedGuest = match
                            } else {
                                activeSafeModePrompt = flagged
                            }
                        },
                        onDismiss: {
                            deps.tweakCrashGuard.clearCrashLoop(for: flagged.appIdentifier)
                        }
                    )
                }
            }
        }
        .sheet(isPresented: $showingImportSheet) {
            importIPASheet
        }
        .sheet(item: $selectedGuest) { guest in
            GuestAppDetailSheet(guestID: guest.id, fallbackGuest: guest)
                .environmentObject(deps)
        }
        .alert(
            activeSafeModePrompt?.promptTitle ?? "Safe Mode Available — Launch Without Tweaks",
            isPresented: Binding(
                get: { activeSafeModePrompt != nil },
                set: { if !$0 { activeSafeModePrompt = nil } }
            )
        ) {
            if let prompt = activeSafeModePrompt {
                Button("Safe Mode Available — Launch Without Tweaks") {
                    let target = prompt.appIdentifier
                    activeSafeModePrompt = nil
                    Task { await launchGuestWithoutTweaks(target) }
                }
                Button("Dismiss", role: .cancel) {
                    activeSafeModePrompt = nil
                }
            }
        } message: {
            Text(activeSafeModePrompt?.promptMessage ?? "")
        }
        .alert(
            "Container action failed",
            isPresented: Binding(get: { actionError != nil }, set: { if !$0 { actionError = nil } })
        ) {
            Button("OK", role: .cancel) { actionError = nil }
        } message: {
            Text(actionError ?? "")
        }
    }

    // MARK: - Guest Cards List

    private var guestCardsList: some View {
        List {
            if let statusNote {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(SemanticColor.positive.color)
                        Text(statusNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button {
                            self.statusNote = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Section("Installed Guest Containers") {
                ForEach(guests) { guest in
                    GuestContainerRow(
                        guest: guest,
                        onLaunch: {
                            if guest.tweakSafeModeEnabled {
                                activeSafeModePrompt = deps.tweakCrashGuard.record(for: guest.id)
                                    ?? TweakCrashGuardRecord(
                                        appIdentifier: guest.id,
                                        bundleID: guest.bundleID,
                                        displayName: guest.displayName,
                                        hasInjectedTweaks: true,
                                        tweakSafeModeEnabled: true,
                                        consecutiveRapidCrashCount: max(2, guest.consecutiveRapidCrashCount)
                                    )
                            } else {
                                Task { await launchGuestNormally(guest.id) }
                            }
                        },
                        onLaunchSafe: {
                            Task { await launchGuestWithoutTweaks(guest.id) }
                        },
                        onOpenDetails: {
                            selectedGuest = guest
                        }
                    )
                }
            }
        }
    }

    private var importIPASheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Pick an unmodified `.ipa` or `.tipa` archive from Files to inspect and register inside an isolated guest container.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    deps.screens.ipaFilePicker { pickedURL in
                        showingImportSheet = false
                        do {
                            // Stage synchronously in the picker callback while Files/iCloud
                            // still grants the security scope; inspection can then be async.
                            let copied = try deps.containers.stageUniqueIncomingFile(from: pickedURL)
                            NotificationCenter.default.post(name: .klyxIPAImported, object: copied)
                        } catch {
                            actionError = error.localizedDescription
                        }
                    }
                } header: {
                    Text("Import Guest IPA")
                }
            }
            .navigationTitle("Import IPA")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingImportSheet = false }
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label("No containers yet", systemImage: "shippingbox")
            } description: {
                Text("Import an IPA and it runs here in an isolated sandbox with portable .klyxappbackup data snapshots.")
            } actions: {
                Button("Import IPA") { showingImportSheet = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(spacing: 8) {
                Label("No containers yet", systemImage: "shippingbox")
                Text("Import an IPA and it runs here in an isolated sandbox with portable .klyxappbackup data snapshots.")
                Button("Import IPA") { showingImportSheet = true }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    // MARK: - Launch Actions

    private func launchGuestNormally(_ guestID: String) async {
        do {
            try await deps.containers.launch(guestID)
        } catch {
            if let record = deps.tweakCrashGuard.record(for: guestID), record.tweakSafeModeEnabled {
                activeSafeModePrompt = record
            } else {
                actionError = error.localizedDescription
            }
        }
    }

    private func launchGuestWithoutTweaks(_ guestID: String) async {
        do {
            statusNote = "Launching without tweaks (configured tweaks preserved)…"
            try await deps.containers.launchWithoutTweaks(guestID)
        } catch {
            actionError = error.localizedDescription
        }
    }
}
