//
//  SettingsTab.swift
//  KlyxSign/Features/Settings
//
//  Tab shell for settings. Hosts `HostSettingsView` (the host's own sections) and, as a
//  navigation destination, the vendored signing settings.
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
            HostSettingsView()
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
    private static let noticeURL = link("https://github.com/raynmahbub/KlyxSign/blob/main/NOTICE")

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
                Link(destination: Self.noticeURL) {
                    Label("NOTICE & third-party attribution", systemImage: "doc.plaintext")
                }
            }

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
