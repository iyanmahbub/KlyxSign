//
//  AnisetteSettingsView.swift
//  KlyxSign/Features/Settings
//
//  Configurable Anisette source picker (Automatic, Community Server, Local AltServer,
//  On-Device) and `/v3/client_info` latency/reachability probe.
//  Strict Foundation + SwiftUI only; talks exclusively through `deps.anisetteSource`.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct AnisetteSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer

    @State private var selectedMode: AnisetteSourceMode = .automatic
    @State private var communityURL: String = AnisettePreset.defaultURL
    @State private var localHost: String = ""
    @State private var testing = false
    @State private var healthReport: AnisetteHealthReport?
    @State private var loaded = false

    private var draftSource: AnisetteSource {
        switch selectedMode {
        case .automatic:
            return .automatic(communityURL: communityURL, localHost: localHost)
        case .communityServer:
            return .communityServer(url: communityURL)
        case .localAltServer:
            return .localAltServer(host: localHost)
        case .onDevice:
            return .onDevice
        }
    }

    var body: some View {
        Form {
            sourceModeSection
            sourceDetailSection
            fallbackChainSection
            healthCheckSection
        }
        .navigationTitle("Anisette Source")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadCurrentSelectionIfNeeded()
        }
        .onChange(of: draftSource) { newValue in
            guard loaded else { return }
            deps.anisetteSource.setSource(newValue)
        }
    }

    private var sourceModeSection: some View {
        Section {
            Picker("Source mode", selection: $selectedMode) {
                ForEach(AnisetteSourceMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Text(selectedMode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Apple Account Anisette")
        } footer: {
            Text("GrandSlam sign-in aligns User-Agent and X-MMe-Client-Info with the active server's /v3/client_info metadata (com.apple.akd/1.0).")
        }
    }

    @ViewBuilder
    private var sourceDetailSection: some View {
        if selectedMode == .automatic || selectedMode == .communityServer {
            Section("Community server") {
                ForEach(deps.anisetteSource.presets) { preset in
                    Button {
                        communityURL = preset.url
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.name)
                                    .foregroundStyle(.primary)
                                Text(preset.url)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if communityURL.trimmingCharacters(in: .whitespacesAndNewlines) == preset.url {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(SemanticColor.positive.color)
                            }
                        }
                    }
                }

                TextField("Custom HTTPS/HTTP URL", text: $communityURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .font(.callout.monospaced())
            }
        }

        if selectedMode == .automatic || selectedMode == .localAltServer {
            Section {
                TextField("host:6969 (e.g. 192.168.1.25:6969)", text: $localHost)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.callout.monospaced())
            } header: {
                Text("Local AltServer")
            } footer: {
                Text("Leave blank to rely on LAN Bonjour discovery (_altserver._tcp), or specify a host and port (defaults to 6969).")
            }
        }

        if selectedMode == .onDevice {
            Section("On-Device Anisette") {
                HStack {
                    Text("Build support")
                    Spacer()
                    StatusPill(
                        title: deps.anisetteSource.isOnDeviceSupported ? "Supported" : "Unavailable",
                        systemImage: deps.anisetteSource.isOnDeviceSupported ? "checkmark.circle" : "xmark.circle",
                        tint: deps.anisetteSource.isOnDeviceSupported ? .positive : .warning
                    )
                }
                Text(deps.anisetteSource.isOnDeviceSupported
                     ? "Local on-device anisette provider is available for Apple ID requests."
                     : "Stock iOS builds cannot generate local anisette data. Switch to Automatic, Community Server, or Local AltServer.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fallbackChainSection: some View {
        let candidates = deps.anisetteSource.fallbackChain(for: draftSource)
        return Section("Resolution order") {
            if candidates.isEmpty {
                Text("Enter a valid server URL or host:6969 address.")
                    .font(.footnote)
                    .foregroundStyle(SemanticColor.warning.color)
            } else {
                ForEach(Array(candidates.enumerated()), id: \.offset) { index, candidate in
                    HStack {
                        Text("\(index + 1).")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                        Text(candidate.label)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                    }
                }
            }
        }
    }

    private var healthCheckSection: some View {
        Section {
            Button {
                Task { await runHealthCheck() }
            } label: {
                HStack {
                    if testing {
                        ProgressView()
                            .padding(.trailing, 4)
                    }
                    Text(testing ? "Probing /v3/client_info…" : "Test Anisette Source")
                }
            }
            .disabled(testing)

            if let report = healthReport {
                healthResultRows(report)
            }
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Probes /v3/client_info without sending your Apple ID or password.")
        }
    }

    @ViewBuilder
    private func healthResultRows(_ report: AnisetteHealthReport) -> some View {
        HStack {
            Text("Status")
            Spacer()
            StatusPill(
                title: report.statusLabel,
                systemImage: report.isReachable ? "checkmark.circle.fill" : "xmark.octagon.fill",
                tint: report.isReachable ? .positive : .critical
            )
        }

        LabeledContent("Endpoint", value: report.resolvedEndpoint)

        if let latency = report.latencyMilliseconds {
            LabeledContent("Latency", value: "\(latency) ms")
        }

        if let info = report.clientInfo {
            LabeledContent("Protocol", value: info.protocolVersion)
            LabeledContent("Client profile", value: info.isMacClient ? "Mac (aligned)" : "Custom")
            Text(info.userAgent)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
        }

        Text(report.detail)
            .font(.footnote)
            .foregroundStyle(report.isReachable ? .secondary : SemanticColor.critical.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func loadCurrentSelectionIfNeeded() {
        guard !loaded else { return }
        let current = deps.anisetteSource.currentSource
        selectedMode = current.mode
        switch current {
        case .automatic(let url, let host):
            communityURL = url.isEmpty ? AnisettePreset.defaultURL : url
            localHost = host
        case .communityServer(let url):
            communityURL = url.isEmpty ? AnisettePreset.defaultURL : url
        case .localAltServer(let host):
            localHost = host
        case .onDevice:
            break
        }
        loaded = true
    }

    private func runHealthCheck() async {
        testing = true
        defer { testing = false }
        deps.anisetteSource.setSource(draftSource)
        healthReport = await deps.anisetteSource.testSource(draftSource)
    }
}
