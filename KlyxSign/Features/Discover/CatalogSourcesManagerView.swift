//
//  CatalogSourcesManagerView.swift
//  KlyxSign/Features/Discover
//
//  Native first-party JSON repository subscription manager for the
//  interoperable repository feed schema published by KlyxSign.
//  Communicates exclusively through `RepositoryCatalogPort`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct CatalogSourcesManagerView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @State private var newSourceURL = ""
    @State private var isAdding = false
    @State private var isRefreshing = false
    @State private var healthEntries: [CatalogSourceHealth] = []
    @State private var errorMessage: String?

    var body: some View {
        List {
            addSourceSection
            quickPresetsSection
            subscribedSourcesSection
        }
        .navigationTitle("Manage Sources")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshAll() }
                } label: {
                    if isRefreshing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isRefreshing)
            }
        }
        .onAppear(perform: reloadHealth)
        .alert(
            "Source Error",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var addSourceSection: some View {
        Section {
            HStack(spacing: KlyxTokens.Spacing.small) {
                TextField("https://example.com/source.json", text: $newSourceURL)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(isAdding ? "Adding…" : "Add") {
                    Task { await submitSource(newSourceURL) }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isAdding || newSourceURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("Subscribe to Source")
        } footer: {
            Text("Supports the interoperable KlyxSign JSON repository feed over HTTPS.")
        }
    }

    private var quickPresetsSection: some View {
        Section("First-Party Feeds") {
            Button {
                Task { await submitSource(Klyx.sourceFeedURL) }
            } label: {
                Label("Add KlyxSign Stable Feed", systemImage: "checkmark.seal")
            }
            .disabled(isAdding)

            Button {
                Task { await submitSource(Klyx.betaFeedURL) }
            } label: {
                Label("Add KlyxSign Nightly Beta Feed", systemImage: "sparkles")
            }
            .disabled(isAdding)
        }
    }

    @ViewBuilder
    private var subscribedSourcesSection: some View {
        Section("Subscribed Repositories (\(healthEntries.count))") {
            if healthEntries.isEmpty {
                Text("No repositories added yet.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(healthEntries) { entry in
                    sourceRow(entry)
                        .swipeActions {
                            Button(role: .destructive) {
                                deps.repository.removeSource(entry.id)
                                reloadHealth()
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    private func sourceRow(_ entry: CatalogSourceHealth) -> some View {
        HStack(spacing: KlyxTokens.Spacing.small) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name)
                    .font(.headline)
                Text(entry.url)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(statusText(for: entry))
                    .font(.caption)
                    .foregroundStyle(entry.isEnabled && entry.status.isHealthy ? SemanticColor.positive.color : SemanticColor.warning.color)
            }
            Spacer()
            Toggle(
                "Enabled",
                isOn: Binding(
                    get: { entry.isEnabled },
                    set: { enabled in
                        deps.repository.setSourceEnabled(enabled, id: entry.id)
                        reloadHealth()
                    }
                )
            )
            .labelsHidden()
        }
        .padding(.vertical, 2)
    }

    private func statusText(for entry: CatalogSourceHealth) -> String {
        guard entry.isEnabled else { return "Paused" }
        if let diagnostic = entry.status.diagnostic, !diagnostic.isEmpty {
            return "\(entry.status.badgeTitle) — \(diagnostic)"
        }
        return entry.status.badgeTitle
    }

    private func reloadHealth() {
        healthEntries = deps.repository.sourceHealth()
    }

    private func submitSource(_ raw: String) async {
        isAdding = true
        defer { isAdding = false }
        do {
            try await deps.repository.addSource(raw)
            if raw == newSourceURL {
                newSourceURL = ""
            }
            reloadHealth()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshAll() async {
        isRefreshing = true
        defer { isRefreshing = false }
        _ = await deps.repository.refreshCatalog()
        reloadHealth()
    }
}
