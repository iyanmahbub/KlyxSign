//
//  DiscoverTab.swift
//  KlyxSign
//
//  Embeds KlyxSignerUI's repository browser.
//
//  Verified dependency: SourcesView reads and writes `AppState.shared` through
//  @EnvironmentObject (declared in Engines/KlyxSignerUI/Sources/SourcesView.swift), and
//  its repo model is `RepoSource` / `RepoApp` from Models.swift. It has no other
//  environment requirements, so it drops in as-is.
//
//  LiveContainer also ships an AltStore-source browser (LCAltStoreSourcesView) — but it
//  is reachable only through LCTabView, which we do not embed, and its source store is
//  LiveContainer's own model. Using one repo browser (SayoSign's) avoids two competing
//  source models in one app; its "add source" flow already accepts AltStore/SideStore/
//  Feather/ESign repository JSON (see SourcesView.swift).
//

import SwiftUI

struct DiscoverTab: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            SourcesView()
                .navigationTitle("Discover")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}
