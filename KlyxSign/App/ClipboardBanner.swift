//
//  ClipboardBanner.swift
//  KlyxSign/App
//
//  One-tap floating glass pill shown when the clipboard holds an IPA URL, an
//  itms-services link, or a repository JSON URL (or `github:owner/repo`).
//  Actions route through the same code paths as the deep links — this is a
//  shortcut, never a parallel installer.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct ClipboardBanner: View {
    @EnvironmentObject private var deps: DependencyContainer
    @EnvironmentObject private var workspace: KlyxWorkspace
    @Environment(\.openURL) private var openURL

    let offer: ClipboardOffer
    @State private var busy = false
    @State private var note: String?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: offer.kind.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 28, height: 28)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(offer.kind.title)
                    .font(.system(.caption, design: .rounded).weight(.bold))
                    .lineLimit(1)
                Text(offer.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button(actionTitle) {
                    Task { await performAction() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            Button {
                deps.clipboard.dismissCurrentOffer()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.body)
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss clipboard suggestion")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .klyxGlassCard(cornerRadius: 18, interactive: true)
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
        .overlay(alignment: .bottom) {
            if let note {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var actionTitle: String {
        switch offer.kind {
        case .ipaArchive: return "Review"
        case .itmsServices: return "Open"
        case .repoSource, .githubShorthand: return "Add"
        }
    }

    private func performAction() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }

        switch offer.kind {
        case .ipaArchive:
            guard let url = URL(string: offer.payload) else { return fail("Not a valid URL.") }
            deps.report(job: .download, progress: 0, subject: url.lastPathComponent)
            do {
                let local = try await deps.transport.downloadIPA(from: url)
                deps.report(job: nil, progress: 1, status: "Downloaded")
                deps.clipboard.dismissCurrentOffer()
                NotificationCenter.default.post(name: .klyxIPAImported, object: local)
            } catch {
                deps.report(job: nil, progress: 1, status: "Failed")
                fail(error.localizedDescription)
            }
        case .itmsServices:
            guard let url = URL(string: offer.payload) else { return fail("Not a valid URL.") }
            deps.clipboard.dismissCurrentOffer()
            openURL(url)
        case .repoSource, .githubShorthand:
            // Same policy gate as the deep link and the add-source sheet: no raw
            // pasteboard text reaches the network without normalize().
            guard SourceURLPolicy.normalize(offer.payload) != nil else {
                return fail("That source address isn't allowed (https links and github:owner/repo only).")
            }
            do {
                try await deps.repository.addSource(offer.payload)
                note = "Source added — see Sources."
                deps.clipboard.dismissCurrentOffer()
                workspace.tab = .sources
            } catch {
                fail(error.localizedDescription)
            }
        }
    }

    private func fail(_ message: String) {
        workspace.routerError = message
    }
}
