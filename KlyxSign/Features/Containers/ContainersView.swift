//
//  ContainersView.swift
//  KlyxSign/Features/Containers
//
//  The Containers tab. Everything here talks to `DependencyContainer` and the ports in
//  Shared/Ports.swift; nothing in this file names an engine type, a file system call or
//  the keychain. The guest list itself is rendered by the vendored app-list screen,
//  which the container hands over as `screens.containersScreen()`.
//
//  Safe Mode banner: non-intrusive, sits above the list, and carries the one action that
//  matters — turn tweaks back on (or keep them off) without hunting through the guest's
//  settings screen.
//

import SwiftUI
import UniformTypeIdentifiers

struct ContainersView: View {
    @EnvironmentObject private var deps: DependencyContainer
    @State private var picking = false
    @State private var importError: String?

    var body: some View {
        NavigationStack {
            Group {
                if guests.isEmpty {
                    emptyState
                } else {
                    deps.screens.containersScreen()
                }
            }
            .navigationTitle("Containers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        picking = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("Import IPA")
                }
            }
            .fileImporter(isPresented: $picking,
                          allowedContentTypes: [.ipa],
                          allowsMultipleSelection: false) { result in
                guard case let .success(urls) = result, let url = urls.first else { return }
                Task {
                    do {
                        let copied = try await deps.containers.importIPA(from: url)
                        // Routing is the shell's job (it owns the install sheet).
                        NotificationCenter.default.post(name: .klyxIPAImported, object: copied)
                    } catch {
                        importError = error.localizedDescription
                    }
                }
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if deps.safeModePort.isActive {
                SafeModeBanner(
                    guestName: deps.safeModePort.faultingGuestName,
                    onDisable: { deps.safeModePort.setActive(false) },
                    onKeepOff: { deps.safeModePort.setActive(true) }
                )
            }
        }
        .alert("Could not import that IPA",
               isPresented: Binding(get: { importError != nil },
                                    set: { if !$0 { importError = nil } })) {
            Button("OK", role: .cancel) { importError = nil }
        } message: {
            Text(importError ?? "")
        }
    }

    /// Recomputed on every body evaluation, which happens whenever the container (and
    /// therefore the runtime's observable state) changes. Reading the guest list is
    /// cheap: it maps the in-memory model, it does not scan the file system.
    private var guests: [GuestAppSummary] { deps.containers.guests() }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No containers yet", systemImage: "shippingbox")
        } description: {
            Text("Import an IPA and it runs here, without installing or expiring.")
        } actions: {
            Button("Import IPA") { picking = true }
                .buttonStyle(.borderedProminent)
        }
    }
}

/// The banner. Not an alert: it must not steal focus from the list, and it has to stay
/// readable while the user decides which tweak caused the problem.
struct SafeModeBanner: View {
    let guestName: String?
    let onDisable: () -> Void
    let onKeepOff: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.title3)
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 3) {
                Text("Safe Mode Active — Tweaks Disabled")
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            VStack(spacing: 6) {
                Button("Enable", action: onDisable)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityHint("Turns tweak injection back on for the next launch.")
                Button("Keep off", action: onKeepOff)
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityHint("Leaves tweaks disabled and hides this banner.")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.thinMaterial)
        .overlay(alignment: .bottom) {
            Divider()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Safe Mode active. Tweaks are disabled. \(detail)")
    }

    private var detail: String {
        if let guestName {
            return "\(guestName) did not finish launching last time. It will run without "
                + "tweaks so you can open it and remove the faulty one."
        }
        return "The next launch runs without tweaks. Turn them back on once you have "
            + "removed the faulty one."
    }
}
