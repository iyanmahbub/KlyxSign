//
//  ContainersView.swift
//  KlyxSign/Features/Containers
//
//  The Containers tab. Everything here talks to `DependencyContainer` and the ports in
//  KlyxShared capability ports; nothing in this file names an engine type, `FileManager`,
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
    @State private var showingQRScanner = false
    @State private var showingDirectURL = false
    @State private var directURL = ""
    @State private var runtimeFilter: RuntimeFilter = .all
    @State private var selectedGuest: GuestAppSummary?
    @State private var activeSafeModePrompt: TweakCrashGuardRecord?
    @State private var actionError: String?
    @State private var statusNote: String?

    private var guests: [GuestAppSummary] { deps.containers.guests() }

    private var flaggedCrashRecords: [TweakCrashGuardRecord] { deps.tweakCrashGuard.flaggedRecords() }

    /// The two chrome roots (vendored runtime list vs. guest cards) unify here so
    /// the navigation-stack modifiers apply to one concrete opaque type.
    @ViewBuilder
    private var rootContent: some View {
        if showingVendoredList {
            deps.screens.containersScreen()
        } else {
            guestCardsList
        }
    }

    @ToolbarContentBuilder
    private var mainToolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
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
            Menu {
                ForEach(KlyxPlusAction.allCases) { action in
                    Button {
                        deps.appearance.update { $0.plusAction = action }
                        performPlusAction(action)
                    } label: {
                        if deps.appearance.preferences.plusAction == action {
                            Label(action.title, systemImage: "checkmark")
                        } else {
                            Label(action.title, systemImage: action.systemImage)
                        }
                    }
                }
            } label: {
                Label("Add", systemImage: "plus")
            } primaryAction: {
                performPlusAction(deps.appearance.preferences.plusAction)
            }
            .accessibilityLabel("Add app — \(deps.appearance.preferences.plusAction.title)")
        }
    }

    @ViewBuilder
    private var safeModeBanners: some View {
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

    var body: some View {
        NavigationStack {
            rootContent
                .navigationTitle("Containers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { mainToolbar }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            safeModeBanners
        }
        .sheet(isPresented: $showingImportSheet) {
            importIPASheet
        }
        .sheet(isPresented: $showingDirectURL) {
            directURLSheet
        }
        .fullScreenCover(isPresented: $showingQRScanner) {
            deps.screens.qrScannerScreen { code in
                showingQRScanner = false
                NotificationCenter.default.post(name: .klyxCodeScanned, object: code)
            }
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

    private var homeScreenApps: [SignedAppSummary] { deps.library.apps().filter { !$0.isContainerApp } }

    private var showsGuests: Bool { runtimeFilter != .homeScreen }
    private var showsHomeScreen: Bool { runtimeFilter != .guestRuntime }

    private var pulseSection: some View {
        Section {
            KlyxPulseHeader()
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 2, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            RuntimeQuickActions(onImportIPA: { showingImportSheet = true },
                                onScanQR: { showingQRScanner = true })
                .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

            Picker("Runtime", selection: $runtimeFilter) {
                ForEach(RuntimeFilter.allCases) { filter in
                    Text(filter.title).tag(filter)
                }
            }
            .pickerStyle(.segmented)
            .controlSize(.large)
            .listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 10, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private var guestCardsList: some View {
        List {
            pulseSection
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

            if showsGuests {
            Section("Installed Guest Containers") {
                if guests.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "shippingbox")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("No containers yet")
                                .font(.subheadline.weight(.semibold))
                            Text("Import an IPA to run it here in an isolated sandbox.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Import") { showingImportSheet = true }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                }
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

            if showsHomeScreen {
                homeScreenSection
            }
        }
    }

    // MARK: - Home Screen (signed) section

    @ViewBuilder
    private var homeScreenSection: some View {
        Section {
            if homeScreenApps.isEmpty {
                Text("Nothing signed yet. IPAs signed for the Home Screen appear here with their profile expiry.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(homeScreenApps) { app in
                    homeScreenRow(app)
                }
            }
            NavigationLink {
                SignedLibraryView()
            } label: {
                Label("Open Full Signed Library", systemImage: "square.stack.3d.up.fill")
            }
        } header: {
            Text("Home Screen — Signed Apps")
        } footer: {
            Text("Batch refresh, safe-mode launch and removal live in the full library view.")
        }
    }

    private func refreshHomeApp(_ app: SignedAppSummary) async {
        do {
            let result = try await deps.appRefresh.refreshSignedApp(appID: app.id)
            statusNote = result.outcomeMessage
        } catch {
            statusNote = nil
            actionError = error.localizedDescription
        }
    }

    private func performPlusAction(_ action: KlyxPlusAction) {
        switch action {
        case .files: showingImportSheet = true
        case .url: showingDirectURL = true
        case .lan: NotificationCenter.default.post(name: .klyxTabRequested, object: KlyxRequestedTab.sources.rawValue)
        case .qr: showingQRScanner = true
        }
    }

    private var directURLSheet: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Paste a direct `https://` link to an `.ipa`/`.tipa`, or a repository `.json` feed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("https://example.com/app.ipa", text: $directURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                } header: {
                    Text("Direct URL")
                }
            }
            .navigationTitle("Add from URL")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showingDirectURL = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Open") {
                        let code = directURL.trimmingCharacters(in: .whitespacesAndNewlines)
                        directURL = ""
                        showingDirectURL = false
                        guard !code.isEmpty else { return }
                        NotificationCenter.default.post(name: .klyxCodeScanned, object: code)
                    }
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

private enum RuntimeFilter: String, CaseIterable, Identifiable {
    case all, guestRuntime, homeScreen

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .guestRuntime: return "Guest Runtime"
        case .homeScreen: return "Home Screen"
        }
    }
}

private extension ContainersView {
    private func homeScreenRow(_ app: SignedAppSummary) -> some View {
        HStack(spacing: 12) {
            KlyxExpiryRing(fraction: expiryFraction(for: app),
                           centerText: expiryCenter(for: app),
                           urgency: expiryUrgency(for: app))
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .font(.body.weight(.semibold))
                    .lineLimit(1)
                Text("\(app.bundleID) · v\(app.version)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(app.trustStatus.pillTitle + " · " + (app.certificateName.isEmpty ? "identity" : app.certificateName))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                Task { await refreshHomeApp(app) }
            } label: {
                if deps.appRefresh.refreshingAppID == app.id {
                    ProgressView()
                } else {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
            }
            .tint(.green)
            .disabled(deps.appRefresh.isRefreshing)
        }
        .contextMenu {
            Button {
                Task { await refreshHomeApp(app) }
            } label: {
                Label("Refresh in place", systemImage: "arrow.clockwise.circle")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(app.name), \(app.trustStatus.pillTitle), \(expiryCenter(for: app)) left")
    }

    private func expiryFraction(for app: SignedAppSummary) -> Double {
        guard let expiresAt = app.expiresAt else { return 1 }
        let now = Date()
        let start = app.signedAt ?? now.addingTimeInterval(-7 * 24 * 3600)
        let total = max(1, start.distance(to: expiresAt))
        return min(1, max(0, now.distance(to: expiresAt)) / total)
    }

    private func expiryCenter(for app: SignedAppSummary) -> String {
        guard let expiresAt = app.expiresAt else { return "—" }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expiresAt).day ?? 0
        return days >= 0 ? "\(days)d" : "0d"
    }

    private func expiryUrgency(for app: SignedAppSummary) -> ExpiryUrgency {
        guard let expiresAt = app.expiresAt else { return .healthy }
        let days = Calendar.current.dateComponents([.day], from: Date(), to: expiresAt).day ?? 0
        if days < 0 { return .expired }
        if days <= 30 { return .expiringSoon }
        return .healthy
    }
}
