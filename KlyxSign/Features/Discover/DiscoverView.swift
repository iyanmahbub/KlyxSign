//
//  DiscoverView.swift
//  KlyxSign/Features/Discover
//
//  Repository browsing. The catalogue data comes from `RepositoryCatalogPort`; the
//  browsing screen itself is the vendored one, handed over by `ScreenFactoryPort`.
//
//  Adding a source goes through the port so this file never parses repository JSON and
//  never touches `AppState`.
//

import SwiftUI

struct DiscoverView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var newSource = ""
    @State private var adding = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            deps.screens.repositoryScreen()
                .navigationTitle("Discover")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            adding = true
                        } label: {
                            Label("Add Source", systemImage: "link.badge.plus")
                        }
                    }
                }
        }
        .sheet(isPresented: $adding) { addSourceSheet }
        .alert("Could not add that source",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var addSourceSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://example.com/repo.json", text: $newSource)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } footer: {
                    Text("AltStore, SideStore, Feather and ESign repository JSON are "
                        + "accepted. The source is fetched once and stored locally.")
                }

                if !deps.repository.sources().isEmpty {
                    Section("Current sources") {
                        ForEach(deps.repository.sources()) { source in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name).font(.subheadline.weight(.medium))
                                Text(source.url).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .onDelete { offsets in
                            let all = deps.repository.sources()
                            for index in offsets { deps.repository.removeSource(all[index].id) }
                        }
                    }
                }
            }
            .navigationTitle("Add source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { adding = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        let raw = newSource
                        Task {
                            do {
                                try await deps.repository.addSource(raw)
                                newSource = ""
                                adding = false
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .disabled(newSource.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
