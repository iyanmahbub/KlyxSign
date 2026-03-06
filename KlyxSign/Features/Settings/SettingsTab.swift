//
//  SettingsTab.swift
//  KlyxSign/Features/Settings
//
//  Tab shell for the unified, searchable six-section settings index. Detail
//  destinations remain inside the same settings navigation stack.
//
//  Everything that used to read `BackgroundRenewalService.shared` /
//  `LocalTransferService.shared` directly now goes through the ports, so this file has
//  no engine or service imports at all.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SettingsTab: View {
    var body: some View {
        NavigationStack {
            UnifiedSettingsSections()
        }
    }
}

// MARK: - Background & transfer

struct ServicesSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer

    @State private var renewing = false
    @State private var lastRenewal: RenewalReport?
    @State private var transferError: String?

    var body: some View {
        Form {
            renewalSection
            transferSection
            if !deps.transport.receivedFiles.isEmpty {
                receivedFilesSection
            }
        }
        .navigationTitle("Background & Transfer")
        .alert("Transfer error", isPresented: isShowingTransferError) {
            Button("OK", role: .cancel) { transferError = nil }
        } message: {
            Text(transferError ?? "")
        }
    }

    private var isShowingTransferError: Binding<Bool> {
        Binding(
            get: { transferError != nil },
            set: { newValue in if !newValue { transferError = nil } }
        )
    }

    private var renewalSection: some View {
        Section {
            if let lastRenewal {
                LabeledContent("Last run", value: lastRenewal.summary)
                if !lastRenewal.failures.isEmpty {
                    Text(lastRenewal.failures.joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            } else {
                LabeledContent("Status", value: "Not run yet")
            }

            Button(renewing ? "Checking…" : "Check now") {
                Task {
                    renewing = true
                    lastRenewal = await deps.runRenewal()
                    renewing = false
                }
            }
            .disabled(renewing)
        } header: {
            Text("Background renewal")
        } footer: {
            Text("iOS decides when background refresh runs; it is a request, not a schedule. Certificates that expire within two days are checked when it fires. You can also request a check using the Shortcuts automation below.")
        }
    }

    private var transferSection: some View {
        Section {
            if let endpoint = deps.transport.endpoint {
                LabeledContent("LAN URL") {
                    Text(endpoint.absoluteString)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            if let dav = deps.transport.webDAVURL {
                LabeledContent("WebDAV URL") {
                    Text(dav.absoluteString)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                }
            }
            if let pin = deps.transport.sessionPIN {
                LabeledContent("Session PIN") {
                    Text(pin)
                        .font(.title2.monospaced())
                        .textSelection(.enabled)
                }
            }
            if let qr = deps.transport.lanQRCode {
                LANQRCodeView(matrix: qr)
            }

            Button(deps.transport.isRunning ? "Stop transfer server" : "Start transfer server") {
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
        } header: {
            Text("Local transfer")
        } footer: {
            Text(transferFooterText)
        }
    }

    private var transferFooterText: String {
        let portString = String(Klyx.transferPort)
        return "Listens on port \(portString) over plain HTTP on your local network. Uploads and WebDAV writes need the 6-digit session PIN shown above, so a stranger on public Wi-Fi cannot push files. Mount the WebDAV URL in Finder (Connect to Server) or Explorer. Import certificates only from Files."
    }

    private var receivedFilesSection: some View {
        Section {
            ForEach(deps.transport.receivedFiles) { file in
                ReceivedFileRow(file: file)
            }
        } header: {
            Text("Received files")
        } footer: {
            Text("IPAs land in the Pre-Flight Audit queue automatically. Other files are stored in the Inbox for later use.")
        }
    }
}

private struct ReceivedFileRow: View {
    let file: LANReceivedFile

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(file.fileName)
                .font(.callout)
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
    }
}

// MARK: - LAN QR code

/// Renders a QR module matrix with plain SwiftUI rectangles (no CoreImage or
/// UIKit, which Features/ may not import). The matrix comes from the transport
/// port; the quiet zone keeps scanners happy.
struct LANQRCodeView: View {
    let matrix: QRCodeMatrix

    private let cell: CGFloat = 6

    var body: some View {
        VStack(spacing: 0) {
            ForEach(0..<matrix.size, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<matrix.size, id: \.self) { col in
                        Rectangle()
                            .fill(matrix.modules[row][col] ? Color.black : Color.white)
                            .frame(width: cell, height: cell)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityLabel("QR code for the LAN transfer URL")
        .frame(maxWidth: .infinity)
    }
}

// MARK: - About

struct KlyxAboutView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var releaseChannel: KlyxReleaseChannel = .stable
    @State private var checkingRelease = false
    @State private var updateReport: KlyxSelfUpdateReport?
    @State private var updateError: String?

    private static func link(_ string: String) -> URL {
        guard let url = URL(string: string) else {
            preconditionFailure("Invalid URL literal: \(string)")
        }
        return url
    }

    private static let portalURL = link("https://raynmahbub.github.io/KlyxSign/")
    private static let githubURL = link("https://github.com/raynmahbub/KlyxSign")
    private static let stableFeedURL = link(Klyx.sourceFeedURL)
    private static let nightlyFeedURL = link(Klyx.betaFeedURL)
    private static let licenseURL = link("https://github.com/raynmahbub/KlyxSign/blob/main/LICENSE")

    private var updateSection: some View {
        Section {
            Picker("Release channel", selection: $releaseChannel) {
                ForEach(KlyxReleaseChannel.allCases) { channel in
                    Text(channel.title).tag(channel)
                }
            }

            Button {
                deps.feedback.selection()
                Task { await checkRelease() }
            } label: {
                HStack(spacing: 8) {
                    if checkingRelease { ProgressView().controlSize(.small) }
                    Text(checkingRelease ? "Checking official feed…" : "Check for updates")
                    Spacer()
                    if !checkingRelease {
                        Image(systemName: "arrow.clockwise")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .disabled(checkingRelease)

            if let updateReport {
                if let release = updateReport.release {
                    HStack {
                        Text("Feed version")
                        Spacer()
                        StatusPill(
                            title: updateReport.isCurrent ? "Up to date" : updateStatus(updateReport),
                            systemImage: updateReport.isCurrent ? "checkmark.circle.fill" : "arrow.down.circle.fill",
                            tint: updateReport.isCurrent ? .positive : .warning
                        )
                    }
                    LabeledContent("Installed", value: updateReport.installedVersion)
                    LabeledContent("Available", value: release.version)
                    if let minimumOS = release.minimumOS {
                        LabeledContent("Minimum iOS", value: "iOS \(minimumOS)+")
                    }
                    if let publishedAt = release.publishedAt {
                        LabeledContent("Published", value: publishedAt.formatted(date: .abbreviated, time: .shortened))
                    }
                    Link(destination: release.releaseURL) {
                        Label("Open official GitHub release", systemImage: "arrow.up.right.square")
                    }
                    Link(destination: release.downloadURL) {
                        Label("Download release IPA", systemImage: "square.and.arrow.down")
                    }
                    if let sha256 = release.sha256Hex {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Feed SHA-256")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(sha256)
                                .font(.caption2.monospaced())
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } else {
                    Label("No release is published on the \(releaseChannel.title) feed yet.",
                          systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Text("Checked \(updateReport.checkedAt.formatted(date: .omitted, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if let updateError {
                Text(updateError)
                    .font(.footnote)
                    .foregroundStyle(SemanticColor.critical.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text("KlyxSign updates")
        } footer: {
            Text("Checks KlyxSign’s official release feed. A feed checksum is publisher-provided metadata, not an independent signature. KlyxSign never replaces itself or installs an update in the background; use a sideload workflow you trust.")
        }
    }

    private func updateStatus(_ report: KlyxSelfUpdateReport) -> String {
        switch report.isNewer {
        case .some(true): return "Update available"
        case .some(false): return "Different build"
        case .none: return "Comparison unavailable"
        }
    }

    private func checkRelease() async {
        checkingRelease = true
        updateError = nil
        defer { checkingRelease = false }
        do {
            updateReport = try await deps.selfUpdate.check(
                channel: releaseChannel,
                installedVersion: Klyx.version
            )
        } catch {
            updateReport = nil
            updateError = error.localizedDescription
        }
    }

    var body: some View {
        Form {
            Section {
                KlyxSourceIdentityCard()
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            } header: {
                Text("Brandmark")
            }

            Section {
                LabeledContent("Product", value: "KlyxSign")
                LabeledContent("Version", value: Klyx.version)
                LabeledContent("Developer", value: "Rayn Mahbub (@raynmahbub)")
                LabeledContent("Bundle", value: Klyx.bundleID)
                LabeledContent("License", value: "AGPL-3.0")
            } header: {
                Text("KlyxSign")
            } footer: {
                Text("KlyxSign is free software: you may use, study, share and improve it under the GNU Affero General Public License. Corresponding source is always available at the GitHub repository.")
            }

            Section("Links") {
                Link(destination: Self.portalURL) {
                    Label("Website & portal", systemImage: "globe")
                }
                Link(destination: Self.githubURL) {
                    Label("GitHub · raynmahbub/KlyxSign", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: Self.licenseURL) {
                    Label("LICENSE (AGPL-3.0)", systemImage: "doc.text")
                }
            }

            updateSection

            Section("Release feeds") {
                Link(destination: Self.stableFeedURL) {
                    Label("Stable · source.json", systemImage: "shippingbox")
                }
                Link(destination: Self.nightlyFeedURL) {
                    Label("Beta / Nightly · nightly.json", systemImage: "moon.stars")
                }
            }

            Section("App identity") {
                LabeledContent("URL scheme", value: "\(Klyx.urlScheme)://")
                LabeledContent("App group", value: Klyx.appGroupID)
                LabeledContent("Floor", value: "iOS 16.0+")
            }
        }
        .navigationTitle("About")
    }
}
