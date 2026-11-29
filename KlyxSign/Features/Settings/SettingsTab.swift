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

import KlyxShared
import SwiftUI

struct SettingsTab: View {
    var body: some View {
        NavigationStack {
            HostSettingsView()
        }
    }
}

// MARK: - Background renewal

struct ServicesSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer

    @State private var renewing = false
    @State private var lastRenewal: RenewalReport?

    var body: some View {
        Form {
            renewalSection
        }
        .navigationTitle("Background Renewal")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var renewalSection: some View {
        Section {
            if let lastRenewal {
                LabeledContent("Last run", value: lastRenewal.summary)
                if !lastRenewal.failures.isEmpty {
                    Text(lastRenewal.failures.joined(separator: "\n"))
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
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
            Text("iOS decides when background refresh runs; this is a request, not a schedule. Certificates expiring within two days are checked when the system grants background time. You can also request a check with Shortcuts.")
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
                LabeledContent("Product", value: Klyx.displayName)
                LabeledContent("Version", value: Klyx.version)
                LabeledContent("Developer", value: "Rayn Mahbub (@raynmahbub)")
                LabeledContent("Bundle", value: Klyx.bundleID)
                LabeledContent("License", value: Klyx.licenseName)
            } header: {
                Text("About KlyxSign")
            } footer: {
                Text("KlyxSign is an original iOS signing and guest-runtime app. Vendored copyright notices and license texts remain intact in NOTICE and Engines/. The complete corresponding source is available from the project repository.")
            }
            Section("Project links") {
                if let website = URL(string: Klyx.websiteURL) {
                    Link("Website / offline portal", destination: website)
                }
                if let repository = URL(string: Klyx.repositoryURL) {
                    Link("GitHub", destination: repository)
                }
                if let source = URL(string: Klyx.sourceCodeURL) {
                    Link("KlyxSign source repository", destination: source)
                }
            }
            Section("Release feeds") {
                if let stable = URL(string: Klyx.sourceFeedURL) {
                    Link("Stable release feed", destination: stable)
                }
                if let nightly = URL(string: Klyx.betaFeedURL) {
                    Link("Nightly release feed", destination: nightly)
                }
            }
            Section("App identity") {
                LabeledContent("URL scheme", value: "\(Klyx.urlScheme)://")
                LabeledContent("App group", value: Klyx.appGroupID)
            }
        }
        .navigationTitle("About KlyxSign")
    }
}
