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

struct HostSettingsView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @State private var searchText = ""

    var body: some View {
        List {
            if matches("Signing & Apple Account", terms: ["signing identity certificate credentials p12 provisioning Apple ID account"] ) {
                signingSection
            }
            if matches("Appearance & Feedback", terms: ["theme color accent haptics vibration dark light system"] ) {
                AppearanceSettingsSection()
            }
            if matches("Install & Guest Runtime", terms: ["delivery transport route Home Screen container guest pairing device"] ) {
                installSection
            }
            if matches("Sources & Local Network", terms: ["repository feed LAN transfer WebDAV QR code PIN Wi-Fi"] ) {
                sourcesSection
            }
            if matches("Data, Backup & Automation", terms: ["kept originals encrypted vault backup renewal Shortcuts Siri refresh"] ) {
                dataSection
            }
            if matches("About & Legal", terms: ["Rayn Mahbub developer website GitHub AGPL license notice source"] ) {
                aboutSection
            }
            if hasNoMatches {
                Section {
                    Label("No settings match ‘\(searchText)’", systemImage: "magnifyingglass")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Settings")
        .searchable(text: $searchText,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search settings")
    }

    private var signingSection: some View {
        Section("Signing & Apple Account") {
            NavigationLink {
                deps.screens.signingSettingsScreen()
                    .navigationTitle("Signing & Apple Account")
            } label: {
                Label("Signing and Apple Account controls", systemImage: "signature")
            }
            NavigationLink {
                EngineCertificatesView()
            } label: {
                LabeledContent {
                    Text("\(deps.certificates.certificates().count)")
                        .foregroundStyle(.secondary)
                } label: {
                    Label("Signing identities & certificates", systemImage: "checkmark.seal")
                }
            }
        }
    }

    private var installSection: some View {
        Section("Install & Guest Runtime") {
            Picker("Default route", selection: Binding(
                get: { deps.installRouting.preference },
                set: { deps.installRouting.preference = $0; deps.feedback.selection() }
            )) {
                ForEach(InstallRoutePreference.allCases) { preference in
                    Text(preference.title).tag(preference)
                }
            }
            .pickerStyle(.menu)
            Text(routePreferenceDetail)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Delivery transport", selection: Binding(
                get: { deps.appDelivery.transportMode },
                set: { deps.appDelivery.transportMode = $0; deps.feedback.selection() }
            )) {
                ForEach(InstallTransportMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
            Text(deps.appDelivery.transportMode.summary)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            NavigationLink {
                OnDeviceSetupView()
            } label: {
                Label("On-Device Setup & Pairing", systemImage: "iphone.and.arrow.forward")
            }
            NavigationLink {
                DeliveryRecoveryView()
            } label: {
                Label("Delivery recovery", systemImage: "checkmark.arrow.trianglehead.counterclockwise")
            }
            Label(deps.deviceInstall?.isTunnelAvailable == true
                  ? "Pairing tunnel included in this build"
                  : "Pairing tunnel unavailable in this build",
                  systemImage: deps.deviceInstall?.isTunnelAvailable == true
                    ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(deps.deviceInstall?.isTunnelAvailable == true
                                 ? SemanticColor.positive.color : SemanticColor.warning.color)
        }
    }

    private var sourcesSection: some View {
        Section("Sources & Local Network") {
            LabeledContent("Repository feeds", value: "\(deps.repository.sources().count)")
            LabeledContent("LAN transfer", value: deps.transport.isRunning ? "Running" : "Stopped")
            Button {
                workspace.tab = .sources
                deps.feedback.selection()
            } label: {
                Label("Manage Sources & Local Network", systemImage: "list.bullet.rectangle")
            }
        }
    }

    private var dataSection: some View {
        Section("Data, Backup & Automation") {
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
            NavigationLink {
                VaultBackupView()
            } label: {
                Label("Encrypted backup", systemImage: "lock.doc")
            }
            NavigationLink {
                ServicesSettingsView()
            } label: {
                Label("Background renewal", systemImage: "arrow.triangle.2.circlepath")
            }
            SiriAutomationSection()
        }
    }

    private var aboutSection: some View {
        Section("About & Legal") {
            KlyxSourceIdentityCard()
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            NavigationLink {
                KlyxAboutView()
            } label: {
                Label("About, license & notices", systemImage: "info.circle")
            }
        }
    }

    private var routePreferenceDetail: String {
        switch deps.installRouting.preference {
        case .smartRoute:
            return "KlyxSign checks push notifications and extensions, then recommends the compatible route."
        case .homeScreen:
            return "Always prepare for Home Screen installation; pre-flight still warns about profile and capability requirements."
        case .guestRuntime:
            return "Prefer the isolated guest runtime; pre-flight still explains capabilities that may not work there."
        }
    }

    private var hasNoMatches: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !matches("Signing & Apple Account", terms: ["signing identity certificate credentials p12 provisioning Apple ID account"])
            && !matches("Appearance & Feedback", terms: ["theme color accent haptics vibration dark light system"])
            && !matches("Install & Guest Runtime", terms: ["delivery transport route Home Screen container guest pairing device"])
            && !matches("Sources & Local Network", terms: ["repository feed LAN transfer WebDAV QR code PIN Wi-Fi"])
            && !matches("Data, Backup & Automation", terms: ["kept originals encrypted vault backup renewal Shortcuts Siri refresh"])
            && !matches("About & Legal", terms: ["Rayn Mahbub developer website GitHub AGPL license notice source"])
    }

    private func matches(_ section: String, terms: [String]) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return ([section] + terms).joined(separator: " ").localizedCaseInsensitiveContains(query)
    }
}

// MARK: - Siri & Automation

struct SiriAutomationSection: View {
    @EnvironmentObject private var deps: DependencyContainer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Siri & Automation", systemImage: "mic.badge.plus")
                .font(.subheadline.weight(.semibold))

            Text("Two Shortcuts actions are available. Add them to a Personal Automation "
                 + "to request an expiry or update check. iOS controls execution.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            deps.screens.shortcutsLink()
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Vault backup

struct VaultBackupView: View {
    @EnvironmentObject private var deps: DependencyContainer

    @State private var password = ""
    @State private var confirming = ""
    @State private var busy = false
    @State private var exported: URL?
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
                deps.screens.vaultBackupFilePicker { pickedURL in
                    do {
                        let stagedURL = try deps.containers.stageUniqueIncomingFile(from: pickedURL)
                        Task { await restore(stagedURL) }
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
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
        defer { deps.containers.discardStagedFile(url) }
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
