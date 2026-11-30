//
//  DiscoverView.swift
//  KlyxSign/Features/Discover
//
//  Deduplicated multi-source Discover catalog (`CatalogAppEntry` & `CatalogAppOffering`)
//  with category pills (`All`, `Utilities`, `Social`, `Emulators`, `Media`, `Developer`),
//  fast search across app name, developer, and bundle ID, per-source health badges,
//  and an App Detail sheet for switching between sources or older versions.
//
//  Strict boundary: imports `Foundation` and `SwiftUI` only; never names engine types,
//  `FileManager`, `URLSession`, or `AppState`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var categorySelection

    @State private var selectedCategory: CatalogCategory = .all
    @State private var searchQuery = ""
    @State private var debouncedSearchQuery = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var selectedEntry: CatalogAppEntry?
    @State private var isRefreshing = false
    @State private var downloadingOfferingID: String?
    @State private var error: String?

    private var snapshot: CatalogSnapshot {
        deps.repository.catalogSnapshot()
    }

    private var filteredEntries: [CatalogAppEntry] {
        let skipped = deps.sourceRules.skippedBundleIDs()
        let pinned = deps.sourceRules.pinnedBundleIDs()
        // Pinned apps sort first (stable otherwise); skipped apps are hidden from
        // the catalog entirely and from update suggestions.
        return snapshot.entries
            .filter { entry in
                entry.matches(category: selectedCategory, searchQuery: debouncedSearchQuery)
                    && !skipped.contains(entry.bundleIdentifier)
            }
            .enumerated()
            .sorted { lhs, rhs in
                let lp = pinned.contains(lhs.element.bundleIdentifier) ? 0 : 1
                let rp = pinned.contains(rhs.element.bundleIdentifier) ? 0 : 1
                if lp != rp { return lp < rp }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    var body: some View {
        NavigationStack {
            unifiedCatalogBody
                .klyxScrollEdgeSoft()
                .navigationTitle("Discover")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $searchQuery,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search app name, developer, or bundle ID"
                )
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            workspace.tab = .sources
                            deps.feedback.selection()
                        } label: {
                            Label("Sources", systemImage: "list.bullet.rectangle")
                        }
                    }
                }
                .task {
                    if !deps.repository.sources().isEmpty && snapshot.entries.isEmpty {
                        await refreshCatalog()
                    }
                }
        }
        .onChange(of: searchQuery) { value in
            searchDebounceTask?.cancel()
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
                debouncedSearchQuery = value
            }
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            // Preserve the latest query if the user changes tabs during the debounce.
            debouncedSearchQuery = searchQuery
        }
        .sheet(item: $selectedEntry) { entry in
            CatalogAppDetailSheet(
                entry: entry,
                downloadingOfferingID: downloadingOfferingID,
                pinned: deps.sourceRules.pinnedBundleIDs().contains(entry.bundleIdentifier),
                skipped: deps.sourceRules.skippedBundleIDs().contains(entry.bundleIdentifier),
                onTogglePin: { deps.sourceRules.setPinned($0, bundleID: entry.bundleIdentifier) },
                onToggleSkip: { deps.sourceRules.setSkipped($0, bundleID: entry.bundleIdentifier) },
                onDownload: { offering in
                    Task { await downloadAndRoute(entry: entry, offering: offering) }
                })
        }
        .alert(
            "Discover action failed",
            isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
        ) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    // MARK: - Unified Catalog Body

    @ViewBuilder
    private var unifiedCatalogBody: some View {
        if deps.repository.sources().isEmpty {
            emptySourcesView
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    categoryPillsBar
                    sourceHealthStrip
                    catalogListSection
                }
                .padding(.vertical, 10)
            }
            .refreshable {
                await refreshCatalog()
            }
        }
    }

    private var categoryPillsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(CatalogCategory.allCases) { category in
                    let isSelected = selectedCategory == category
                    Button {
                        deps.feedback.selection()
                        if reduceMotion {
                            selectedCategory = category
                        } else {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                                selectedCategory = category
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: category.systemImage)
                                .font(.caption2.weight(.semibold))
                            Text(category.title)
                                .font(.caption.weight(.semibold))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .matchedGeometryEffect(id: "discover.selectedCategory", in: categorySelection)
                            } else {
                                Capsule().fill(Color.secondary.opacity(0.14))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(category.title)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder
    private var sourceHealthStrip: some View {
        let healthList = snapshot.sourceHealth
        if !healthList.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(healthList) { source in
                        SourceHealthBadgeChip(source: source) {
                            workspace.tab = .sources
                            deps.feedback.selection()
                        }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private var catalogListSection: some View {
        if filteredEntries.isEmpty {
            VStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title2)
                    .foregroundStyle(.secondary)
                Text(snapshot.entries.isEmpty ? "No apps found across enabled sources" : "No matching apps")
                    .font(.headline)
                Text(snapshot.entries.isEmpty
                     ? "Pull to refresh your repositories or check source health badges above."
                     : "Try switching categories or clearing your search query.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
        } else {
            VStack(spacing: 10) {
                HStack {
                    Text("\(filteredEntries.count) Unified App\(filteredEntries.count == 1 ? "" : "s")")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    }
                }
                .padding(.horizontal, 16)

                ForEach(filteredEntries) { entry in
                    CatalogAppCardRow(
                        entry: entry,
                        isDownloading: entry.offerings.contains { $0.id == downloadingOfferingID },
                        isPinned: deps.sourceRules.pinnedBundleIDs().contains(entry.bundleIdentifier),
                        onOpenDetail: { selectedEntry = entry },
                        onQuickGet: {
                            if let top = entry.defaultOffering {
                                Task { await downloadAndRoute(entry: entry, offering: top) }
                            }
                        }
                    )
                    .padding(.horizontal, 16)
                }
            }
        }
    }

    @ViewBuilder
    private var emptySourcesView: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label("No repository sources yet", systemImage: "globe")
            } description: {
                Text("Subscribe to compatible JSON catalog feeds. Duplicate bundle IDs merge automatically into one unified card.")
            } actions: {
                Button("Add Source") {
                    workspace.tab = .sources
                    deps.feedback.selection()
                }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            VStack(spacing: 10) {
                Label("No repository sources yet", systemImage: "globe")
                    .font(.headline)
                Text("Subscribe to compatible JSON catalog feeds. Duplicate bundle IDs merge automatically into one unified card.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Add Source") {
                    workspace.tab = .sources
                    deps.feedback.selection()
                }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        }
    }

    // MARK: - Actions

    private func refreshCatalog() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await deps.repository.refreshCatalog()
    }

    private func downloadAndRoute(entry: CatalogAppEntry, offering: CatalogAppOffering) async {
        guard downloadingOfferingID == nil else { return }
        guard let remoteURL = URL(string: offering.downloadURL) else {
            error = "Invalid download URL for \(entry.name) (\(offering.version))."
            return
        }
        downloadingOfferingID = offering.id
        deps.report(job: .download, progress: 0, subject: entry.name)
        defer { downloadingOfferingID = nil }

        do {
            let localURL = try await deps.transport.downloadIPA(from: remoteURL,
                                                                 expectedSHA256: offering.sha256)
            deps.report(job: nil, progress: 1, status: "Downloaded")
            selectedEntry = nil
            NotificationCenter.default.post(name: .klyxIPAImported, object: localURL)
        } catch {
            deps.report(job: nil, progress: 1, status: "Failed")
            self.error = error.localizedDescription
        }
    }

    private func statusIcon(for item: CatalogSourceHealth) -> String {
        guard item.isEnabled else { return "pause.circle" }
        switch item.status {
        case .healthy: return "checkmark.circle.fill"
        case .degraded: return "exclamationmark.triangle.fill"
        case .unreachable: return "wifi.exclamationmark"
        }
    }

    private func statusTint(for item: CatalogSourceHealth) -> SemanticColor {
        guard item.isEnabled else { return .neutral }
        switch item.status {
        case .healthy: return .positive
        case .degraded: return .warning
        case .unreachable: return .critical
        }
    }
}
