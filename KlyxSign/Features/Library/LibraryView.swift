//
//  LibraryView.swift
//  KlyxSign/Features/Library
//
//  Signed apps, plus the install-routing sheet.
//
//  Naming note: this file is the host's library screen; the vendored one it embeds is
//  `LibraryView` in Engines/KlyxSignerUI, which arrives through `ScreenFactoryPort`.
//  Keeping the host type names distinct (`LibraryView` here would collide in one module)
//  is why this one is `SignedLibraryView` and the tab wires it up by its real name.
//

import SwiftUI

struct SignedLibraryView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var removing: SignedAppSummary?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if signed.isEmpty {
                    if #available(iOS 17.0, *) {
                        ContentUnavailableView {
                            Label("Nothing signed yet", systemImage: "checkmark.seal")
                        } description: {
                            Text("Apps you sign appear here with their certificate and date.")
                        }
                    } else {
                        VStack(spacing: 8) {
                            Label("Nothing signed yet", systemImage: "checkmark.seal")
                            Text("Apps you sign appear here with their certificate and date.")
                        }
                        .padding()
                    }
                } else {
                    List {
                        ForEach(signed) { app in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(app.name).font(.body.weight(.medium))
                                HStack(spacing: 6) {
                                    Text(app.bundleID).lineLimit(1).truncationMode(.middle)
                                    if let date = app.signedAt {
                                        Text("·")
                                        Text(date.formatted(date: .abbreviated, time: .shortened))
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .swipeActions {
                                Button(role: .destructive) { remove(app) } label: {
                                    Label("Remove", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Library")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        deps.screens.libraryScreen()
                            .navigationTitle("Signer library")
                    } label: {
                        Label("Signer", systemImage: "signature")
                    }
                }
            }
        }
        .alert("Could not remove that entry",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var signed: [SignedAppSummary] { deps.library.apps() }

    private func remove(_ app: SignedAppSummary) {
        do {
            try deps.library.remove(app.id)
        } catch {
            self.error = error.localizedDescription
        }
    }
}
