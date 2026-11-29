//
//  SourcesHubView.swift
//  KlyxSign/Features/Sources
//
//  Repository feed management and local-network transfer. Every operation crosses a
//  shared port; the feature does not know about engines, URLSession, or the file system.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SourcesHubView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @State private var sourceURL = ""
    @State private var searchText = ""
    @State private var isAdding = false
    @State private var isRefreshing = false
    @State private var transferError: String?

    private var healthItems: [CatalogSourceHealth] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = deps.repository.sourceHealth()
        guard !query.isEmpty else { return items }
        return items.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.url.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                repositorySection
                localTransferSection
                if !deps.transport.receivedFiles.isEmpty {
                    receivedFilesSection
                }
                browseSection
            }
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search source name or URL")
            .refreshable { await refreshSources() }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        deps.feedback.impact()
                        Task { await refreshSources() }
                    } label: {
                        if isRefreshing {
                            ProgressView()
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(isRefreshing)
                    .accessibilityLabel(isRefreshing ? "Refreshing sources" : "Refresh sources")
                }
            }
        }
        .alert("Sources or transfer action failed",
               isPresented: Binding(get: { transferError != nil },
                                    set: { if !$0 { transferError = nil } })) {
            Button("OK", role: .cancel) { transferError = nil }
        } message: {
            Text(transferError ?? "")
        }
    }

    private var repositorySection: some View {
        Section {
            if healthItems.isEmpty {
                noSourcesView
                    .listRowBackground(Color.clear)
            } else {
                ForEach(healthItems) { item in
                    sourceRow(item)
                }
                .onDelete(perform: removeSources)
            }

            HStack(spacing: 10) {
                TextField("https://example.com/source.json", text: $sourceURL)
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("Repository feed URL")

                Button {
                    Task { await addSource(sourceURL) }
                } label: {
                    if isAdding {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isAdding || sourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityLabel("Add repository feed")
            }

            HStack(spacing: 10) {
                Button("KlyxSign Stable") {
                    Task { await addSource(Klyx.sourceFeedURL) }
                }
                .disabled(isAdding || deps.repository.sources().contains { $0.url == Klyx.sourceFeedURL })
                Button("KlyxSign Nightly") {
                    Task { await addSource(Klyx.betaFeedURL) }
                }
                .disabled(isAdding || deps.repository.sources().contains { $0.url == Klyx.betaFeedURL })
            }
            .font(.caption.weight(.semibold))
        } header: {
            Text("Repository feeds · \(deps.repository.sources().count)")
        } footer: {
            Text("A failed feed is isolated from other sources. Discover merges duplicate bundle IDs and preserves older versions for review.")
        }
    }

    @ViewBuilder
    private var noSourcesView: some View {
        let title = searchText.isEmpty ? "No sources yet" : "No matching sources"
        let detail = searchText.isEmpty
            ? "Add a compatible AltStore, SideStore, Feather, or ESign JSON feed to populate Discover."
            : "Try a different name or URL."
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: "list.bullet.rectangle")
            } description: {
                Text(detail)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Label(title, systemImage: "list.bullet.rectangle")
                    .font(.headline)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
    }

    private func sourceRow(_ item: CatalogSourceHealth) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Toggle(isOn: Binding(
                get: { item.isEnabled },
                set: { deps.repository.setSourceEnabled($0, id: item.id) }
            )) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name)
                        .font(.body.weight(.semibold))
                    Text(item.url)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                }
            }
            HStack(spacing: 8) {
                StatusPill(title: item.isEnabled ? item.status.badgeTitle : "Disabled",
                           systemImage: statusIcon(for: item),
                           tint: statusTint(for: item))
                if let lastCheckedAt = item.lastCheckedAt {
                    Text("Checked \(lastCheckedAt, style: .relative) ago")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            if let diagnostic = item.status.diagnostic, item.isEnabled {
                Text(diagnostic)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 4)
    }

    private var localTransferSection: some View {
        Section {
            HStack(spacing: 10) {
                Image(systemName: deps.transport.isRunning ? "wifi" : "wifi.slash")
                    .foregroundStyle(deps.transport.isRunning ? SemanticColor.positive.color : .secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(deps.transport.isRunning ? "Ready on your local network" : "Local transfer is stopped")
                        .font(.subheadline.weight(.semibold))
                    Text("Upload an IPA from a nearby browser; the app will open its pre-flight review.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if let endpoint = deps.transport.endpoint {
                LabeledContent("LAN URL", value: endpoint.absoluteString)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            if let webDAVURL = deps.transport.webDAVURL {
                LabeledContent("WebDAV", value: webDAVURL.absoluteString)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            if let pin = deps.transport.sessionPIN {
                LabeledContent("Session PIN", value: pin)
                    .font(.title3.monospaced().weight(.semibold))
                    .textSelection(.enabled)
            }
            if let matrix = deps.transport.lanQRCode {
                LANQRCodeView(matrix: matrix)
                    .accessibilityLabel("QR code for the KlyxSign local transfer address")
            }

            Button(deps.transport.isRunning ? "Stop local transfer" : "Start local transfer") {
                Task {
                    do {
                        if deps.transport.isRunning {
                            deps.transport.stop()
                        } else {
                            try await deps.transport.start()
                        }
                    } catch {
                        transferError = error.localizedDescription
                    }
                }
            }
            .buttonStyle(.borderedProminent)
        } header: {
            Text("Local Network")
        } footer: {
            Text("Uploads and WebDAV writes require the session PIN. The listener uses your local network only and stops when KlyxSign enters the background.")
        }
    }

    private var receivedFilesSection: some View {
        Section {
            ForEach(deps.transport.receivedFiles) { file in
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.fileName)
                        .font(.callout.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 6) {
                        Text(ByteCountFormatter.string(fromByteCount: file.sizeBytes, countStyle: .file))
                        Text("·")
                        Text(file.kind.rawValue)
                        Text("·")
                        Text(file.receivedAt, style: .time)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    Text(file.sha256Hex)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.vertical, 3)
            }
        } header: {
            Text("Received Files")
        } footer: {
            Text("Each IPA is copied into app-owned staging and routed to pre-flight review before signing or installation.")
        }
    }

    @ViewBuilder
    private var browseSection: some View {
        Section("Browse") {
            NavigationLink {
                deps.screens.repositoryScreen()
                    .navigationTitle("Browse Sources")
            } label: {
                Label("Browse source apps", systemImage: "square.grid.2x2")
            }
            Button {
                workspace.tab = .discover
                deps.feedback.selection()
            } label: {
                Label("Open unified Discover catalog", systemImage: "globe")
            }
        }
    }

    private func addSource(_ raw: String) async {
        guard !isAdding else { return }
        isAdding = true
        defer { isAdding = false }
        do {
            try await deps.repository.addSource(raw)
            sourceURL = ""
            deps.feedback.impact()
        } catch {
            transferError = error.localizedDescription
        }
    }

    private func refreshSources() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await deps.repository.refreshCatalog()
    }

    private func removeSources(at offsets: IndexSet) {
        let current = healthItems
        for index in offsets where current.indices.contains(index) {
            deps.repository.removeSource(current[index].id)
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
