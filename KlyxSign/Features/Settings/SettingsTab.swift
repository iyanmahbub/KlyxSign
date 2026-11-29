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
    @State private var transferRunning = false
    @State private var transferError: String?

    var body: some View {
        Form {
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
                Text("iOS decides when background refresh runs; it is a request, not a "
                     + "schedule. Certificates that expire within two days are checked when "
                     + "it fires. You can also request a check using the Shortcuts "
                     + "automation below.")
            }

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
                Text("Listens on port \(String(Klyx.transferPort)) over plain HTTP on your "
                     + "local network. Uploads and WebDAV writes need the 6-digit session "
                     + "PIN shown above, so a stranger on public Wi-Fi cannot push files. "
                     + "Mount the WebDAV URL in Finder (Connect to Server) or Explorer. "
                     + "Import certificates only from Files.")
            }

            if !deps.transport.receivedFiles.isEmpty {
                Section("Received files") {
                    ForEach(deps.transport.receivedFiles) { file in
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
                } footer: {
                    Text("IPAs land in the Pre-Flight Audit queue automatically. Other files are stored in the Inbox for later use.")
                }
            }
        }
        .navigationTitle("Background & Transfer")
        .alert("Transfer error",
               isPresented: Binding(get: { transferError != nil },
                                    set: { if !$0 { transferError = nil } })) {
            Button("OK", role: .cancel) { transferError = nil }
        } message: {
            Text(transferError ?? "")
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
    var body: some View {
        Form {
            Section {
                LabeledContent("Bundle", value: Klyx.bundleID)
                LabeledContent("Scheme", value: "\(Klyx.urlScheme)://")
                LabeledContent("App group", value: Klyx.appGroupID)
            }
            Section("Engines") {
                LabeledContent("Sandbox", value: "LiveContainer (AGPL-3.0)")
                LabeledContent("Signer core", value: "SayoSign KlyxCoreC (GPL-3.0)")
                LabeledContent("Hook", value: "SayoHook → KlyxSubstrate (GPL-3.0)")
            }
            Section {
                Text("KlyxSign builds on two GPL-3.0/AGPL-3.0 projects. Their notices "
                     + "and licences are preserved; complete corresponding source must be "
                     + "offered with any binary. Attribution is in NOTICE, details in "
                     + "Engines/README.md.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
    }
}
