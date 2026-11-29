//
//  SettingsView.swift
//  KlyxSign/Features/Settings
//
//  Host settings: services, vault backup, Siri & Automation, and About.
//
//  The vendored settings screen (Anisette, appearance, pairing) is embedded as a
//  navigation destination through `ScreenFactoryPort` so nothing here names it.
//  This file is `SettingsTab`'s content; the tab shell stays in SettingsTab.swift.
//

import SwiftUI
import KlyxDesignSystem
import KlyxShared
import AppIntents
#if canImport(AppIntentsUI)
import AppIntentsUI
#endif
import UniformTypeIdentifiers

struct HostSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer

    var body: some View {
        Form {
            Section {
                KlyxSourceIdentityCard()
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                    .listRowBackground(Color.clear)
            } header: {
                Text("Header Card")
            } footer: {
                Text("KlyxSign's identity and Stable/Beta release feeds are maintained by Rayn Mahbub.")
            }

            Section {
                NavigationLink {
                    AnisetteSettingsView()
                } label: {
                    LabeledContent {
                        Text(deps.anisetteSource.currentSource.displayName)
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("Anisette Source", systemImage: "server.rack")
                    }
                }

                NavigationLink {
                    deps.screens.signingSettingsScreen()
                        .navigationTitle("Signing")
                } label: {
                    Label("Signing & Apple Account", systemImage: "signature")
                }

                NavigationLink {
                    CredentialHandoffView().environmentObject(deps)
                } label: {
                    Label("Import Existing Signing Credentials", systemImage: "key.horizontal")
                }

                NavigationLink {
                    KeptOriginalsSettingsView()
                } label: {
                    let usage = deps.keptOriginals.usageSummary()
                    LabeledContent {
                        Text(usage.keepOriginalIPAs
                             ? "\(usage.formattedUsed) / \(usage.formattedCap)"
                             : "Off")
                            .foregroundStyle(.secondary)
                    } label: {
                        Label("Kept Originals & Refresh", systemImage: "internaldrive")
                    }
                }
            } header: {
                Text("Signing & Accounts")
            }

            Section("Install & Guest Runtime") {
                NavigationLink {
                    OnDeviceSetupView()
                } label: {
                    Label("On-Device Setup & Pairing", systemImage: "iphone.and.arrow.forward")
                }

                Picker("Delivery transport", selection: Binding(
                    get: { deps.appDelivery.transportMode },
                    set: { deps.appDelivery.transportMode = $0 }
                )) {
                    ForEach(InstallTransportMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Text(deps.appDelivery.transportMode.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                Label(deps.deviceInstall?.isTunnelAvailable == true
                      ? "Pairing tunnel included in this build"
                      : "Pairing tunnel unavailable in this build",
                      systemImage: deps.deviceInstall?.isTunnelAvailable == true
                        ? "checkmark.circle" : "exclamationmark.triangle")
                    .foregroundStyle(deps.deviceInstall?.isTunnelAvailable == true
                                     ? SemanticColor.positive.color : SemanticColor.warning.color)
                Text("Tunnel reachability still requires pairing and a compatible device. Over-the-air installation remains available only when the profile and install-method setting support it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Updates & Diagnostics") {
                NavigationLink {
                    ServicesSettingsView()
                } label: {
                    Label("Background & Transfer", systemImage: "arrow.triangle.2.circlepath")
                }
                NavigationLink {
                    DeliveryRecoveryView()
                } label: {
                    Label("Delivery recovery", systemImage: "checkmark.arrow.trianglehead.counterclockwise")
                }
            }

            Section {
                NavigationLink {
                    VaultBackupView()
                } label: {
                    Label("Encrypted backup", systemImage: "lock.doc")
                }
                SiriAutomationSection()
            } header: {
                Text("Data, Backup & Reset")
            } footer: {
                Text("Open-source component notices, license terms and corresponding source are included in this distribution.")
            }

            Section("About KlyxSign") {
                NavigationLink {
                    KlyxAboutView()
                } label: {
                    Label("About KlyxSign", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("Settings")
    }
}

// MARK: - Siri & Automation

struct SiriAutomationSection: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Siri & Automation", systemImage: "mic.badge.plus")
                .font(.subheadline.weight(.semibold))

            Text("Two Shortcuts actions are available. Add them to a Personal Automation "
                 + "to request an expiry or update check. iOS controls execution.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            // ShortcutsLink opens the app's Shortcuts page, where the intents below are
            // discoverable. Guarded for iOS 16 because AppIntents is unavailable before.
            ShortcutsButton()
        }
        .padding(.vertical, 4)
    }
}

private struct ShortcutsButton: View {
    var body: some View {
        if #available(iOS 16.0, *) {
            // `ShortcutsLink` is an AppIntentsUI view introduced in iOS 16, so it cannot
            // be named in a type that has to exist at the 16.0 deployment floor; it is
            // reached through this available-guarded wrapper.
            ModernShortcutsLink()
        } else {
            Text("Shortcuts actions need iOS 16 or later.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }
}

@available(iOS 16.0, *)
private struct ModernShortcutsLink: View {
    var body: some View { ShortcutsLink() }
}

// MARK: - Vault backup

struct VaultBackupView: View {
    @EnvironmentObject private var deps: DependencyContainer

    @State private var password = ""
    @State private var confirming = ""
    @State private var busy = false
    @State private var exported: URL?
    @State private var restoring = false
    @State private var report: VaultRestoreReport?
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                LabeledContent("Items to back up",
                               value: "\(deps.vault.exportableItemCount())")
            } footer: {
                Text("Repositories, the tweak list and certificate metadata. Private keys and "
                     + ".p12 files are never included: re-import them after a restore.")
            }

            Section("New archive") {
                SecureField("Password", text: $password)
                    .textContentType(.newPassword)
                SecureField("Repeat password", text: $confirming)
                    .textContentType(.newPassword)

                Button(busy ? "Encrypting…" : "Export .klyxbackup") {
                    Task { await exportArchive() }
                }
                .disabled(busy || !canExport)

                if let exported {
                    ShareLink(item: exported) {
                        Label("Share \(exported.lastPathComponent)", systemImage: "square.and.arrow.up")
                    }
                }
            }

            Section {
                Button("Restore from file") { restoring = true }
                    .disabled(busy)
            } footer: {
                if let report {
                    Text("Restored \(report.sources) source(s), \(report.tweaks) tweak reference(s), "
                         + "\(report.certificates) certificate metadata record(s)."
                         + (report.skipped.isEmpty ? "" : "\n\n" + report.skipped.joined(separator: "\n")))
                } else {
                    Text("Restoring replaces nothing: sources are merged, and tweaks must be re-added manually.")
                }
            }
        }
        .navigationTitle("Encrypted backup")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(isPresented: $restoring,
                      allowedContentTypes: [.data],
                      allowsMultipleSelection: false) { result in
            guard case let .success(urls) = result, let url = urls.first else { return }
            do {
                let stagedURL = try deps.containers.stageIncomingFile(from: url)
                Task { await restore(stagedURL) }
            } catch {
                self.error = error.localizedDescription
            }
        }
        .alert("Backup error",
               isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private var canExport: Bool {
        password.count >= 8 && password == confirming
    }

    private func exportArchive() async {
        busy = true
        defer { busy = false }
        do {
            exported = try await deps.vault.export(password: password)
            // Only the confirmation is cleared. "Restore from file" reads the same
            // `password` field (that is the archive's password), so wiping it after
            // every export forced a retype of a password just used.
            confirming = ""
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func restore(_ url: URL) async {
        // Restoring needs the same password, so the user is prompted for it via the
        // field above; an empty field is a real error, not a silent no-op.
        guard !password.isEmpty else {
            error = "Type the archive's password above, then choose the file."
            return
        }
        busy = true
        defer { busy = false }
        do {
            report = try await deps.vault.restore(from: url, password: password)
            password = ""
        } catch {
            self.error = error.localizedDescription
        }
    }
}
