//
//  SourcesTab.swift
//  KlyxSign/Features/Sources
//
//  The Sources tab: repository health + offline copies, per-app skip/pin rules,
//  and the zero-config LAN uploader card. Everything goes through ports —
//  `RepositoryCatalogPort`, `SourceRulesPort`, `DeviceTransportPort` — and the
//  saved-copy badge is driven by `CatalogSourceHealth.isSavedCopy`.
//
//  Note: the file/type are named `SourcesTab`, not `SourcesView`, because the
//  vendored LiveContainer screen owns `SourcesView` and the arch checker forbids
//  Features from naming it.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SourcesTab: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var newSource = ""
    @State private var adding = false
    @State private var errorMessage: String?
    @State private var refreshing = false
    @State private var updateCounts: [String: Int] = [:]
    @State private var refreshToken = UUID()

    private var health: [CatalogSourceHealth] {
        _ = refreshToken
        return deps.repository.sourceHealth()
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    lanUploaderCard
                    addSourceCard
                    savedCopyBanner
                    sourcesList
                    updateRulesCard
                }
                .padding(16)
            }
            .refreshable { await refreshAll() }
            .klyxScrollEdgeSoft()
            .navigationTitle("Sources")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await refreshAll() }
                    } label: {
                        if refreshing {
                            ProgressView().controlSize(.small)
                        } else {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(refreshing)
                    .accessibilityLabel("Refresh sources")
                }
            }
        }
        .alert("Couldn’t add source",
               isPresented: Binding(get: { errorMessage != nil },
                                    set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - LAN uploader

    private var lanUploaderCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "network")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("LAN Upload")
                            .font(.headline)
                        Text("Drop an .ipa from any browser on this network — no cable.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { deps.transport.isRunning },
                        set: { start in
                            Task {
                                if start {
                                    do { try await deps.transport.start() } catch { errorMessage = error.localizedDescription }
                                } else {
                                    deps.transport.stop()
                                }
                            }
                        }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("LAN uploader")
                }

                if let endpoint = lanEndpoint {
                    HStack(spacing: 8) {
                        Text(endpoint)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        ShareLink(item: endpoint) {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share LAN URL")
                    }
                }

                if let pin = deps.transport.sessionPIN {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Session PIN")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(pin)
                                .font(.system(.title3, design: .monospaced).weight(.bold))
                                .monospacedDigit()
                                .textSelection(.enabled)
                        }
                        Spacer()
                        if let qr = deps.transport.lanQRCode {
                            QRMatrixView(matrix: qr)
                                .frame(width: 84, height: 84)
                                .accessibilityLabel("QR code for the LAN uploader")
                        }
                    }
                }

                if !deps.transport.receivedFiles.isEmpty {
                    receivedSummary
                }
            }
        }
    }

    private var lanEndpoint: String? {
        deps.transport.endpoint?.absoluteString
            ?? (deps.transport.isRunning ? "http://klyxsign.local:\(Klyx.transferPort)" : nil)
    }

    private var receivedSummary: some View {
        let files = deps.transport.receivedFiles
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text("Received this session")
                    .font(.caption.weight(.semibold))
                Spacer()
                Text("\(files.count) file\(files.count == 1 ? "" : "s")")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            sparkline(files: files)
            ForEach(files.prefix(4)) { file in
                HStack(spacing: 8) {
                    Image(systemName: icon(for: file.kind))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 18)
                    Text(file.fileName)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(byteCount(file.sizeBytes))
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private func sparkline(files: [LANReceivedFile]) -> some View {
        let sample = files.prefix(16).reversed().map(\.sizeBytes)
        let peak = max(1, sample.max() ?? 1)
        return HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(sample.enumerated()), id: \.offset) { _, bytes in
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.accentColor.opacity(0.35 + 0.65 * Double(bytes) / Double(peak)))
                    .frame(height: max(3, CGFloat(bytes) / CGFloat(peak) * 34))
                    .frame(maxWidth: .infinity)
            }
        }
        .frame(height: 36)
        .accessibilityHidden(true)
    }

    private func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func icon(for kind: LANFileKind) -> String {
        switch kind {
        case .ipa: return "shippingbox"
        case .deb: return "cube.box.fill"
        case .dylib: return "wrench.and.screwdriver"
        case .p12: return "key.fill"
        case .mobileprovision: return "doc.badge.gearshape"
        case .other: return "doc"
        }
    }

    // MARK: - Add source

    private var addSourceCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 8) {
                Text("Add a source")
                    .font(.headline)
                Text("AltStore / KlyxSign feeds (`.json`), or a GitHub shorthand like `github:owner/repo`.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    TextField("https://…/source.json or github:owner/repo", text: $newSource)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textFieldStyle(.roundedBorder)
                        .submitLabel(.done)
                        .onSubmit { Task { await addSource() } }
                    Button {
                        Task { await addSource() }
                    } label: {
                        if adding {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "plus.circle.fill")
                                .font(.title2)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(adding || newSource.trimmingCharacters(in: .whitespaces).isEmpty)
                    .accessibilityLabel("Add source")
                }
            }
        }
    }

    private func addSource() async {
        let raw = newSource.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !adding else { return }
        adding = true
        defer { adding = false }
        do {
            try await deps.repository.addSource(raw)
            newSource = ""
            await refreshAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Offline catalog notice

    @ViewBuilder
    private var savedCopyBanner: some View {
        if health.contains(where: { $0.isSavedCopy }) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "internaldrive.fill")
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Saved Copy in use")
                        .font(.caption.weight(.bold))
                    Text("One or more feeds are unreachable, so KlyxSign is serving the last good archive. Updates resume when the network does.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
            }
            .padding(12)
            .background(SemanticColor.warning.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: - Sources list

    @ViewBuilder
    private var sourcesList: some View {
        let items = health
        if items.isEmpty {
            KlyxCard {
                VStack(spacing: 8) {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("No sources yet")
                        .font(.headline)
                    Text("Add a repository feed above — it is cached so Discover works offline.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
        } else {
            VStack(spacing: 10) {
                ForEach(items) { source in
                    sourceCard(source)
                }
            }
        }
    }

    private func sourceCard(_ source: CatalogSourceHealth) -> some View {
        KlyxCard {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(dotColor(source))
                    .frame(width: 9, height: 9)
                    .padding(.top, 6)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(source.name)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        if source.isSavedCopy {
                            KlyxStatusPill(title: "Saved Copy", systemImage: "internaldrive", tint: .warning)
                        }
                        if let updates = updateCounts[source.name], updates > 0 {
                            KlyxStatusPill(title: "\(updates) update\(updates == 1 ? "" : "s")",
                                           systemImage: "arrow.down.circle",
                                           tint: .positive)
                        }
                    }
                    Text(source.url)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Text(source.isEnabled ? source.status.badgeTitle : "Disabled")
                            .font(.caption2.monospaced())
                            .foregroundStyle(statusColor(source))
                        if let checked = source.lastCheckedAt {
                            Text("· checked \(checked.formatted(.relative(presentation: .named)))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    if let diagnostic = source.status.diagnostic {
                        Text(diagnostic)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 4)
                VStack(spacing: 10) {
                    Toggle("", isOn: Binding(
                        get: { source.isEnabled },
                        set: { deps.repository.setSourceEnabled($0, id: source.id) }
                    ))
                    .labelsHidden()
                    .accessibilityLabel("Enable \(source.name)")
                    Menu {
                        Button(role: .destructive) {
                            deps.repository.removeSource(source.id)
                        } label: {
                            Label("Remove source", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel("Source options")
                }
            }
        }
    }

    private func dotColor(_ source: CatalogSourceHealth) -> Color {
        guard source.isEnabled else { return .secondary }
        switch source.status {
        case .healthy: return .green
        case .degraded: return .orange
        case .unreachable: return .red
        }
    }

    private func statusColor(_ source: CatalogSourceHealth) -> Color {
        guard source.isEnabled else { return .secondary }
        switch source.status {
        case .healthy: return .green
        case .degraded: return .orange
        case .unreachable: return .red
        }
    }

    // MARK: - Update rules (skip / pin)

    private var updateRulesCard: some View {
        KlyxCard {
            VStack(alignment: .leading, spacing: 10) {
                KlyxSectionHeader("Update rules",
                                  subtitle: "Skipped apps are hidden from Discover and update suggestions; pinned apps sort first.")
                let pinned = deps.sourceRules.pinnedBundleIDs().sorted()
                let skipped = deps.sourceRules.skippedBundleIDs().sorted()
                if pinned.isEmpty && skipped.isEmpty {
                    Text("No rules yet. Set Skip / Pin from any app page in Discover.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    if !pinned.isEmpty {
                        Text("PINNED")
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .foregroundStyle(.tertiary)
                        ForEach(pinned, id: \.self) { bundleID in
                            ruleRow(bundleID: bundleID, isPin: true)
                        }
                    }
                    if !skipped.isEmpty {
                        Text("SKIPPED")
                            .font(.system(.caption2, design: .monospaced).weight(.bold))
                            .foregroundStyle(.tertiary)
                            .padding(.top, pinned.isEmpty ? 0 : 4)
                        ForEach(skipped, id: \.self) { bundleID in
                            ruleRow(bundleID: bundleID, isPin: false)
                        }
                    }
                    Button(role: .destructive) {
                        deps.sourceRules.resetAll()
                    } label: {
                        Label("Reset all rules", systemImage: "arrow.counterclockwise")
                            .font(.caption)
                    }
                    .padding(.top, 4)
                }
            }
        }
    }

    private func ruleRow(bundleID: String, isPin: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isPin ? "pin.fill" : "hand.raised.fill")
                .font(.caption)
                .foregroundStyle(Color.accentColor)
                .frame(width: 16)
            Text(bundleID)
                .font(.caption2.monospaced())
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            Button(isPin ? "Unpin" : "Allow") {
                if isPin {
                    deps.sourceRules.setPinned(false, bundleID: bundleID)
                } else {
                    deps.sourceRules.setSkipped(false, bundleID: bundleID)
                }
            }
            .font(.caption2.weight(.semibold))
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 2)
    }

    // MARK: - Refresh

    private func refreshAll() async {
        guard !refreshing else { return }
        refreshing = true
        defer {
            refreshing = false
            refreshToken = UUID()
        }
        _ = await deps.repository.refreshCatalog()
        let report = await deps.repository.checkForUpdates()
        let skipped = deps.sourceRules.skippedBundleIDs()
        var counts: [String: Int] = [:]
        for update in report.updates where !skipped.contains(update.bundleID) {
            counts[update.sourceName, default: 0] += 1
        }
        updateCounts = counts
    }
}

/// Renders a `QRCodeMatrix` with plain SwiftUI rectangles (no CoreImage in Features).
private struct QRMatrixView: View {
    let matrix: QRCodeMatrix

    var body: some View {
        Canvas { context, size in
            let modules = matrix.modules
            guard !modules.isEmpty else { return }
            let cell = size.width / CGFloat(modules.count)
            for (rowIndex, row) in modules.enumerated() {
                for (colIndex, value) in row.enumerated() where value {
                    let rect = CGRect(x: CGFloat(colIndex) * cell,
                                      y: CGFloat(rowIndex) * cell,
                                      width: cell + 0.5,
                                      height: cell + 0.5)
                    context.fill(Path(rect), with: .color(.black))
                }
            }
        }
        .background(Color.white)
        .accessibilityHidden(true)
    }
}
