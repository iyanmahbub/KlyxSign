//
//  SettingsTab.swift
//  KlyxSign
//
//  Embeds KlyxSignerUI's settings view (Anisette server, appearance, pairing) and adds
//  a KlyxSign section for services that only exist here: background renewal and the
//  install-routing policy.
//
//  SettingsView's environment requirements (Engines/KlyxSignerUI/Sources/SettingsView.swift):
//    @EnvironmentObject var state: AppState
//

import SwiftUI
import UniformTypeIdentifiers

struct SettingsTab: View {
    @EnvironmentObject private var state: AppState

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        SettingsView()
                            .navigationTitle("Signing")
                    } label: {
                        Label("Signing & Anisette", systemImage: "signature")
                    }

                    NavigationLink {
                        KlyxServicesSettings()
                    } label: {
                        Label("Background & Transfer", systemImage: "arrow.triangle.2.circlepath")
                    }

                    NavigationLink {
                        KlyxAboutView()
                    } label: {
                        Label("About KlyxSign", systemImage: "info.circle")
                    }
                } footer: {
                    Text("KlyxSign builds on LiveContainer (AGPL-3.0) and SayoSign (GPL-3.0).")
                }
            }
            .navigationTitle("Settings")
        }
    }
}

struct KlyxServicesSettings: View {
    @StateObject private var renewal = BackgroundRenewalService.shared
    @StateObject private var transfer = LocalTransferService.shared
    @State private var renewing = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    Text(renewal.lastResult ?? "Not run yet")
                        .foregroundStyle(.secondary)
                }
                if let run = renewal.lastRun {
                    LabeledContent("Last attempt") {
                        Text(run.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Button(renewing ? "Checking…" : "Check now") {
                    renewing = true
                    Task {
                        await renewal.renewIfNeeded()
                        renewal.schedule()
                        renewing = false
                    }
                }
                .disabled(renewing)
            } header: {
                Text("Background renewal")
            } footer: {
                // Honest about the platform limit rather than implying a guaranteed timer.
                Text("iOS decides when background refresh runs; it is a request, not a schedule. Certificates with \(BackgroundRenewalService.renewalThresholdDays) days or fewer left are checked when it fires.")
            }

            Section {
                if let url = transfer.uploadURL {
                    LabeledContent("Upload URL") {
                        Text(url.absoluteString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                }
                Button(transfer.state == .stopped ? "Start transfer server" : "Stop transfer server") {
                    Task {
                        if case .stopped = transfer.state {
                            await transfer.start()
                        } else {
                            transfer.stop()
                        }
                    }
                }
                if !transfer.receivedFiles.isEmpty {
                    LabeledContent("Received", value: "\(transfer.receivedFiles.count) file(s)")
                }
            } header: {
                Text("Local transfer")
            } footer: {
                Text("Listens on port \(String(Klyx.transferPort)) over plain HTTP on your local network. Anyone who can reach this device and knows the session URL can upload a file; uploads are never run automatically.")
            }
        }
        .navigationTitle("Background & Transfer")
    }
}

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
                Text("Distribution must comply with GPL-3.0/AGPL-3.0: complete corresponding source must be offered. See Engines/README.md.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("About")
    }
}
