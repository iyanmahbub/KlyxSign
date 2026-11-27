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
                     + "it fires. For a guaranteed nightly run, use the Shortcuts "
                     + "automation below.")
            }

            Section {
                if let endpoint = deps.transport.endpoint {
                    LabeledContent("Upload URL") {
                        Text(endpoint.absoluteString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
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
                     + "local network. Anyone who can reach this device and knows the "
                     + "session URL can upload a file; uploads are never run automatically.")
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
                Text("KlyxSign is a rebrand of two GPL-3.0/AGPL-3.0 projects. Their notices "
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
