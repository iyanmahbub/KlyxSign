//
//  ContainersTab.swift
//  KlyxSign
//
//  Embeds LiveContainer's real app-list view unchanged.
//
//  Environment requirements, read from the vendored source rather than assumed:
//    LCAppListView (Engines/KlyxSandbox/LiveContainerSwiftUI/Views/AppList/LCAppListView.swift)
//      @EnvironmentObject var downloadHelper: DownloadHelper
//      @EnvironmentObject var sharedModel: SharedModel
//      @EnvironmentObject var sharedAppSortManager: LCAppSortManager
//  All three are injected at the root (KlyxRootView/KlyxSignApp) and listed here in a
//  comment so the dependency is not invisible.
//
//  LiveContainer's own LCTabView is NOT embedded: it additionally requires a
//  SceneDelegate environment object and drives its own TabView, which would nest a
//  second tab bar inside ours. LCAppListView is the part that matters.
//

import SwiftUI

struct ContainersTab: View {
    @EnvironmentObject private var workspace: KlyxWorkspace
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            LCAppListView()
                .navigationTitle("Containers")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        ImportIPAButton { url in
                            workspace.evaluate(url)
                        }
                    }
                }
                .overlay {
                    if DataManager.shared.model.apps.isEmpty {
                        ContentUnavailableView {
                            Label("No containers yet", systemImage: "shippingbox")
                        } description: {
                            Text("Import an IPA and it runs here, without installing or expiring.")
                        } actions: {
                            ImportIPAButton(title: "Import IPA") { url in
                                workspace.evaluate(url)
                            }
                        }
                    }
                }
        }
    }
}

/// Thin wrapper around `.fileImporter` for IPA selection.
struct ImportIPAButton: View {
    var title: String? = nil
    var onPick: (URL) -> Void

    @State private var showing = false

    var body: some View {
        Group {
            if let title {
                Button(title) { showing = true }
                    .buttonStyle(.borderedProminent)
            } else {
                Button {
                    showing = true
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Import IPA")
            }
        }
        .fileImporter(isPresented: $showing,
                      allowedContentTypes: [.ipa],
                      allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                // fileImporter hands back a security-scoped URL; copy it into our Inbox
                // so later stages (unzip, sign) do not depend on the scope surviving.
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let dest = KlyxPaths.inbox.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
                    onPick(dest)
                }
            }
        }
    }
}
