//
//  ContainerRuntimeInspectorView.swift
//  KlyxSign/Features/Containers
//
//  Native first-party runtime overview screen rendered by `ScreenFactory.containersScreen()`.
//  Strictly uses `DependencyContainer` ports (`ContainerRuntimePort`, `SafeModePort`,
//  `TweakCrashGuardPort`, `GuestContainerPort`) with zero direct system or runtime imports.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct ContainerRuntimeInspectorView: View {

    @EnvironmentObject private var deps: DependencyContainer
    @State private var guests: [GuestAppSummary] = []
    @State private var statusMessage: String?

    var body: some View {
        List {
            Section {
                LabeledContent("Registered Guests", value: "\(guests.count)")
                LabeledContent("Active Session", value: activeGuestLabel)
                LabeledContent(
                    "Global Safe Mode",
                    value: deps.safeModePort.isActive ? "Enabled (Tweaks Paused)" : "Standard"
                )
            } header: {
                Text("Guest Runtime")
            } footer: {
                Text(
                    "Each guest runs in an isolated sandbox container with redirected "
                        + "filesystem, preferences, and credential storage."
                )
            }

            if deps.safeModePort.isActive {
                Section("Safe Mode Override") {
                    Button("Resume Tweak Injection") {
                        deps.safeModePort.setActive(false)
                        refreshGuests()
                    }
                }
            }

            Section("Per-Guest Tweak & Launch Policy") {
                ForEach(guests) { guest in
                    guestPolicyRow(guest)
                }
            }

            if let statusMessage {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear(perform: refreshGuests)
    }

    private var activeGuestLabel: String {
        if let active = guests.first(where: \.isRunning) {
            return active.displayName
        }
        return "Idle"
    }

    @ViewBuilder
    private func guestPolicyRow(_ guest: GuestAppSummary) -> some View {
        VStack(alignment: .leading, spacing: KlyxTokens.Spacing.xSmall) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(guest.displayName)
                        .font(.headline)
                    Text(guest.bundleID)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(
                    "Tweaks",
                    isOn: Binding(
                        get: { guest.tweaksEnabled },
                        set: { enabled in
                            deps.containers.setTweaksEnabled(enabled, for: guest.id)
                            refreshGuests()
                        }
                    )
                )
                .labelsHidden()
            }

            HStack(spacing: KlyxTokens.Spacing.small) {
                Button("Launch") {
                    Task {
                        do {
                            try await deps.containers.launch(guest.id)
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Launch Safe") {
                    Task {
                        do {
                            try await deps.containers.launchWithoutTweaks(guest.id)
                        } catch {
                            statusMessage = error.localizedDescription
                        }
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if !guest.configuredTweaks.isEmpty {
                    Text("\(guest.configuredTweaks.count) tweak(s)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, KlyxTokens.Spacing.xSmall)
    }

    private func refreshGuests() {
        guests = deps.containers.guests()
    }
}
