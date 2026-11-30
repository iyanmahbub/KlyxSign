//
//  SettingsView.swift
//  KlyxSign/Features/Settings
//
//  The unified 6-section settings, searchable:
//    1. Signing & Apple Account
//    2. IPA & Signing Rules
//    3. Delivery, Pairing & LAN
//    4. Appearance & Experience
//    5. Vault, Storage & Diagnostics
//    6. About
//
//  The vendored signer settings remain embedded through `ScreenFactoryPort`
//  (`deps.screens.signingSettingsScreen()`); Features never names the vendored
//  views. Everything else writes through ports.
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
    @State private var query = ""

    var body: some View {
        Form {
            if searchIsEmpty || sectionMatches(["signing & apple account", "signing", "apple", "account", "certificate", "p12", "mobileprovision", "mirror", "anisette", "2fa", "multi", "import", "credentials", "handoff", "enroll", "guest", "engine", "manager", "manage", "export", "delete", "reachability", "endpoint"]) {
                Section("Signing & Apple Account") {
                    if searchIsEmpty || signingSectionTitleMatches || rowMatches(["signing", "apple", "account", "enroll", "2fa", "multi"]) {
                        NavigationLink {
                            deps.screens.signingSettingsScreen()
                                .navigationTitle("Signing & Apple Account")
                        } label: {
                            Label("Signing & Apple Account", systemImage: "signature")
                        }
                    }
                    if searchIsEmpty || signingSectionTitleMatches || rowMatches(["import", "p12", "mobileprovision", "credentials", "handoff"]) {
                        NavigationLink {
                            CredentialHandoffView().environmentObject(deps)
                        } label: {
                            Label("Import Existing Signing Credentials", systemImage: "key.horizontal")
                        }
                    }
                    if searchIsEmpty || signingSectionTitleMatches || rowMatches(["mirror", "guest", "certificate", "engine"]) {
                        NavigationLink {
                            CertificateMirrorView()
                        } label: {
                            Label("Guest Certificate Mirror", systemImage: "arrow.triangle.2.circlepath.circle")
                        }
                    }
                    if searchIsEmpty || signingSectionTitleMatches || rowMatches(["certificate", "manager", "manage", "import", "export", "delete"]) {
                        NavigationLink {
                            EngineCertificatesView()
                        } label: {
                            Label("Certificate Manager", systemImage: "checkmark.seal")
                        }
                    }
                    if searchIsEmpty || signingSectionTitleMatches || rowMatches(["anisette", "reachability", "endpoint"]) {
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
                    }
                }
            }

            if searchIsEmpty || sectionMatches(["ipa & signing rules", "ipa", "signing", "rules", "route", "strip", "watch", "extensions", "app groups", "safe mode", "smart", "cleanup"]) {
                Section {
                    NavigationLink {
                        SigningRulesView()
                    } label: {
                        LabeledContent {
                            Text(deps.signingRules.rules.defaultRoute.title)
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("IPA & Signing Rules", systemImage: "wand.and.stars")
                        }
                    }
                } header: {
                    Text("IPA & Signing Rules")
                } footer: {
                    Text("Smart Route / Home Screen / Guest Runtime, default strip seeds, Safe Mode Guard and post-install cleanup.")
                }
            }

            if searchIsEmpty || sectionMatches(["delivery, pairing & lan", "delivery", "pairing", "lan", "ota", "localdevvpn", "transfer", "originals", "recovery", "tunnel", "transport"]) {
                Section("Delivery, Pairing & LAN") {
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

                    NavigationLink {
                        KeptOriginalsSettingsView()
                    } label: {
                        Label("Keep Originals & Refresh", systemImage: "internaldrive")
                    }

                    NavigationLink {
                        ServicesSettingsView()
                    } label: {
                        Label("Background & LAN Transfer", systemImage: "arrow.triangle.2.circlepath")
                    }

                    NavigationLink {
                        DeliveryRecoveryView()
                    } label: {
                        Label("Delivery recovery", systemImage: "checkmark.arrow.trianglehead.counterclockwise")
                    }
                }
            }

            if searchIsEmpty || sectionMatches(["appearance & experience", "appearance", "experience", "theme", "accent", "tab", "launch", "game", "streamer", "redact", "live activities", "haptics", "icon"]) {
                Section {
                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        LabeledContent {
                            Text(deps.appearance.preferences.theme.title)
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("Appearance & Experience", systemImage: "paintpalette")
                        }
                    }
                } header: {
                    Text("Appearance & Experience")
                } footer: {
                    Text("Seven themes, eight accents, the launch tab, tab order, icon-only bar, Game Mode, streamer redaction, Live Activities and haptics.")
                }
            }

            if searchIsEmpty || sectionMatches(["vault, storage & diagnostics", "vault", "backup", "restore", "klyxbackup", "storage", "logs", "diagnostics", "siri", "shortcuts", "redact"]) {
                Section("Vault, Storage & Diagnostics") {
                    NavigationLink {
                        VaultBackupView()
                    } label: {
                        Label("Encrypted backup (.klyxbackup)", systemImage: "lock.doc")
                    }

                    storageGauge
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))

                    ShareLink(item: redactedLogText(),
                              subject: Text("KlyxSign redacted diagnostics")) {
                        Label("Share redacted diagnostics", systemImage: "doc.text.magnifyingglass")
                    }

                    SiriAutomationSection()
                }
            }

            if searchIsEmpty || sectionMatches(["about klyxsign", "about", "version", "license", "agpl", "github", "rayn", "website", "portal", "feed"]) {
                Section("About") {
                    NavigationLink {
                        KlyxAboutView()
                    } label: {
                        Label("About KlyxSign", systemImage: "info.circle")
                    }
                }
            }
        }
        .navigationTitle("Settings")
        .searchable(text: $query, prompt: "Search settings")
        .klyxScrollEdgeSoft()
    }

    // MARK: - Search

    private var searchIsEmpty: Bool {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var signingSectionTitleMatches: Bool {
        rowMatches(["signing & apple account"])
    }

    private func rowMatches(_ keywords: [String]) -> Bool {
        SettingsSearch.matches(query, keywords: keywords)
    }

    private func sectionMatches(_ keywords: [String]) -> Bool {
        rowMatches(keywords)
    }

    // MARK: - Storage gauge

    private var storageGauge: some View {
        let usage = deps.keptOriginals.usageSummary()
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Kept originals", systemImage: "internaldrive")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(usage.formattedUsed) / \(usage.formattedCap)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            ProgressView(value: usage.usageFraction)
                .tint(.accentColor)
                .accessibilityLabel("Kept originals storage")
                .accessibilityValue("\(Int(usage.usageFraction * 100)) percent used")
            Text("\(usage.itemCount) archive\(usage.itemCount == 1 ? "" : "s") · \(usage.pinnedCount) pinned · feed cache is included in the app container")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    // MARK: - Redacted diagnostics

    /// A support bundle with nothing identifying the user's apps, credentials or paths.
    private func redactedLogText() -> String {
        let kept = deps.keptOriginals.usageSummary()
        let prefs = deps.appearance.preferences
        let sources = deps.repository.sources().count
        let pinned = deps.sourceRules.pinnedBundleIDs().count
        let skipped = deps.sourceRules.skippedBundleIDs().count
        let certs = deps.certificates.certificates().count
        let mirrored = deps.certificates.certificates().contains(where: \.isMirroredToEngines)
        return """
        KlyxSign — redacted diagnostics
        Version: \(Klyx.version) · Bundle: \(Klyx.bundleID)
        Floor: iOS 16.0 · Build channel: release/nightly per feed
        Appearance: \(prefs.theme.title) · Accent: \(prefs.accent.hex)
        Sources subscribed: \(sources) · Update rules: \(pinned) pinned, \(skipped) skipped
        Certificates enrolled: \(certs) · Guest mirror: \(mirrored ? "mirrored" : "not mirrored")
        Kept originals: \(kept.formattedUsed) of \(kept.formattedCap) across \(kept.itemCount) item(s), \(kept.pinnedCount) pinned
        LAN transfer: \(deps.transport.isRunning ? "running" : "stopped")

        Deliberately excluded: certificate serials, emails, team IDs, bundle identifiers of your apps, file paths, keychain items.
        """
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
                LabeledContent("Format", value: ".klyxbackup · AES-GCM")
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
            } header: {
                Text("Selective restore checklist")
            } footer: {
                if let report {
                    Text("Restored \(report.sources) source(s), \(report.tweaks) tweak reference(s), "
                         + "\(report.certificates) certificate metadata record(s)."
                         + (report.skipped.isEmpty
                            ? " Every item was restored."
                            : "\n\nNot restored:\n" + report.skipped.map { "· \($0)" }.joined(separator: "\n")))
                } else {
                    Text("Restoring merges: sources are added (none replaced), tweak references must be re-applied per app, and certificate metadata never carries a private key. Anything skipped is listed here after the run.")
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
                let stagedURL = try deps.containers.stageUniqueIncomingFile(from: url)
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

// Search is shared by the section and row filters so whitespace and case never
// make a visible result disagree with its containing section.
enum SettingsSearch {
    static func matches(_ query: String, keywords: [String]) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return !needle.isEmpty && keywords.contains { $0.localizedCaseInsensitiveContains(needle) }
    }
}
