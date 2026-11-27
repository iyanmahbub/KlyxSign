//
//  LibraryTab.swift
//  KlyxSign
//
//  Embeds KlyxSignerUI's library of signed apps plus the transfer panel.
//
//  LibraryView's environment requirements (Engines/KlyxSignerUI/Sources/LibraryView.swift):
//    @EnvironmentObject var state: AppState
//  It also drives the sign sheet through `state.pendingSign`, which SayoSignApp handled
//  with a `.sheet(item:)`. That handler lived in the excluded host shell, so it is
//  re-attached here — otherwise tapping an app would set state and nothing would appear.
//

import SwiftUI

struct LibraryTab: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            LibraryView()
                .navigationTitle("Library")
                .navigationBarTitleDisplayMode(.inline)
                .overlay(alignment: .bottom) { TransferBar() }
        }
        // Carried over from the excluded SayoSignApp/RootView.
        .sheet(item: $state.pendingSign) { app in
            SignView(app: app)
                .environmentObject(state)
        }
    }
}

/// Shows the http://klyxsign.local:8080 endpoint and starts/stops the listener.
struct TransferBar: View {
    @StateObject private var transfer = LocalTransferService.shared
    @State private var busy = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi")
                .foregroundStyle(isRunning ? Color.green : Color.secondary)

            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).font(.footnote.weight(.semibold))
                if let url = transfer.uploadURL {
                    Text(url.absoluteString)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } else {
                    Text(statusDetail).font(.caption2).foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button(isRunning ? "Stop" : "Start") {
                busy = true
                Task {
                    if isRunning {
                        transfer.stop()
                    } else {
                        await transfer.start()
                    }
                    busy = false
                }
            }
            .buttonStyle(.bordered)
            .disabled(busy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var isRunning: Bool {
        if case .running = transfer.state { return true }
        return false
    }

    private var statusTitle: String {
        switch transfer.state {
        case .stopped: return "File transfer is off"
        case .starting: return "Starting…"
        case .running: return "Drag a file from your Mac"
        case .failed: return "Transfer failed"
        }
    }

    private var statusDetail: String {
        switch transfer.state {
        case .stopped: return "Start a local server to drop IPAs, .p12 or profiles."
        case .starting: return "Preparing the listener…"
        case .running: return ""
        case let .failed(message): return message
        }
    }
}
