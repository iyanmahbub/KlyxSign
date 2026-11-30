//
//  CatalogAppDetailSheet.swift
//  KlyxSign/Features/Discover
//
//  Unified Discover catalog cards, remote icon placeholder, source health badge chip,
//  and App Detail sheet allowing the user to switch between subscribed sources or older
//  versions (`CatalogAppOffering`) before downloading.
//
//  Strict boundary: imports `Foundation`, `SwiftUI` and the Klyx packages only.
//  Update rules round-trip through callbacks supplied by the caller; this file
//  never touches the container or a port directly.
//

import Foundation
import KlyxDesignSystem
import KlyxShared
import SwiftUI

struct SourceHealthBadgeChip: View {
    let source: CatalogSourceHealth
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 5) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 7, height: 7)
                Text(source.name)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                Text("· \(source.isEnabled ? source.status.badgeTitle : "Off")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var dotColor: Color {
        guard source.isEnabled else { return SemanticColor.neutral.color }
        switch source.status {
        case .healthy: return SemanticColor.positive.color
        case .degraded: return SemanticColor.warning.color
        case .unreachable: return SemanticColor.critical.color
        }
    }
}

struct CatalogAppCardRow: View {
    let entry: CatalogAppEntry
    let isDownloading: Bool
    var isPinned = false
    let onOpenDetail: () -> Void
    let onQuickGet: () -> Void

    var body: some View {
        Button(action: onOpenDetail) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    CatalogRemoteIcon(iconURL: entry.iconURL, fallbackTitle: entry.name)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(entry.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let best = entry.defaultOffering {
                                Text("v\(best.version)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Text(entry.developerName.isEmpty ? entry.bundleIdentifier : entry.developerName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Text(entry.bundleIdentifier)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    Button(action: onQuickGet) {
                        if isDownloading {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Get")
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 10)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(isDownloading || entry.defaultOffering == nil)
                }

                HStack(spacing: 6) {
                    StatusPill(
                        title: entry.category.title,
                        systemImage: entry.category.systemImage,
                        tint: .neutral
                    )
                    if entry.sourceNames.count > 1 {
                        StatusPill(
                            title: "\(entry.sourceNames.count) sources",
                            systemImage: "arrow.triangle.merge",
                            tint: .positive
                        )
                    } else if let primarySource = entry.defaultOffering?.sourceName {
                        StatusPill(
                            title: primarySource,
                            systemImage: "shippingbox",
                            tint: .neutral
                        )
                    }
                    if isPinned {
                        StatusPill(title: "Pinned", systemImage: "pin.fill", tint: .positive)
                    }
                    if entry.offerings.count > 1 {
                        Text("\(entry.offerings.count) versions")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct CatalogRemoteIcon: View {
    let iconURL: String?
    let fallbackTitle: String

    var body: some View {
        Group {
            if let iconURL, let url = URL(string: iconURL) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    case .empty:
                        placeholder.klyxShimmer()
                    case .failure:
                        placeholder
                    @unknown default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(Color.accentColor.opacity(0.16))
            Text(String(fallbackTitle.prefix(1)).uppercased())
                .font(.headline.weight(.bold))
                .foregroundStyle(Color.accentColor)
        }
    }
}

struct CatalogAppDetailSheet: View {
    let entry: CatalogAppEntry
    let downloadingOfferingID: String?
    let onTogglePin: (Bool) -> Void
    let onToggleSkip: (Bool) -> Void
    let onDownload: (CatalogAppOffering) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedOfferingID: String = ""
    @State private var pinnedState: Bool
    @State private var skippedState: Bool

    init(entry: CatalogAppEntry,
         downloadingOfferingID: String?,
         pinned: Bool = false,
         skipped: Bool = false,
         onTogglePin: @escaping (Bool) -> Void = { _ in },
         onToggleSkip: @escaping (Bool) -> Void = { _ in },
         onDownload: @escaping (CatalogAppOffering) -> Void) {
        self.entry = entry
        self.downloadingOfferingID = downloadingOfferingID
        self.onTogglePin = onTogglePin
        self.onToggleSkip = onToggleSkip
        self.onDownload = onDownload
        _pinnedState = State(initialValue: pinned)
        _skippedState = State(initialValue: skipped)
    }

    private var activeOffering: CatalogAppOffering? {
        entry.offerings.first { $0.id == selectedOfferingID } ?? entry.defaultOffering
    }

    var body: some View {
        NavigationStack {
            List {
                headerSection
                selectedOfferingSection
                offeringsPickerSection
                if !entry.localizedDescription.isEmpty {
                    Section("Description") {
                        Text(entry.localizedDescription)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                updateRulesSection
            }
            .navigationTitle(entry.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                if selectedOfferingID.isEmpty, let top = entry.defaultOffering {
                    selectedOfferingID = top.id
                }
            }
        }
    }

    private var headerSection: some View {
        Section {
            HStack(spacing: 14) {
                CatalogRemoteIcon(iconURL: entry.iconURL, fallbackTitle: entry.name)
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(.headline)
                    if !entry.developerName.isEmpty {
                        Text(entry.developerName)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Text(entry.bundleIdentifier)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 4)

            LabeledContent("Category", value: entry.category.title)
            LabeledContent("Available Sources", value: entry.sourceNames.joined(separator: ", "))
        }
    }

    private var updateRulesSection: some View {
        Section {
            Toggle("Pin this app", isOn: Binding(
                get: { pinnedState },
                set: { value in
                    pinnedState = value
                    onTogglePin(value)
                }
            ))
            Toggle("Skip this app", isOn: Binding(
                get: { skippedState },
                set: { value in
                    skippedState = value
                    onToggleSkip(value)
                }
            ))
        } header: {
            Text("Update rules")
        } footer: {
            Text("Skipped apps are hidden from Discover and never surface as update suggestions. Pinned apps sort first.")
        }
    }

    @ViewBuilder
    private var selectedOfferingSection: some View {
        if let offering = activeOffering {
            Section("Selected Build") {
                LabeledContent(offering.allSources.count > 1 ? "Mirrors" : "Source",
                               value: offering.allSources.map(\.name).joined(separator: ", "))
                LabeledContent("Version", value: offering.version)
                if !offering.releaseDate.isEmpty {
                    LabeledContent("Release Date", value: offering.releaseDate)
                }
                LabeledContent("Package Size", value: offering.formattedSize)
                if let sha256 = offering.sha256 {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SHA-256")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(sha256)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }

                Button {
                    onDownload(offering)
                } label: {
                    HStack {
                        Spacer()
                        if downloadingOfferingID == offering.id {
                            ProgressView().controlSize(.small)
                            Text("Downloading…")
                        } else {
                            Label(
                                "Download v\(offering.version) from \(offering.sourceName)",
                                systemImage: "arrow.down.circle.fill"
                            )
                            .font(.callout.weight(.semibold))
                        }
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(downloadingOfferingID != nil)
            }
        }
    }

    private var offeringsPickerSection: some View {
        Section("Switch Source or Version (\(entry.offerings.count))") {
            ForEach(entry.offerings) { offering in
                let isSelected = activeOffering?.id == offering.id
                let isDefault = entry.defaultOffering?.id == offering.id
                Button {
                    selectedOfferingID = offering.id
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text("v\(offering.version)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("· \(offering.sourceName)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                if isDefault {
                                    StatusPill(title: "Latest", systemImage: "sparkles", tint: .positive)
                                }
                            }
                            HStack(spacing: 8) {
                                Text(offering.formattedSize)
                                if !offering.releaseDate.isEmpty {
                                    Text("· \(offering.releaseDate)")
                                }
                                if offering.sha256 != nil {
                                    Text("· SHA-256")
                                }
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(.vertical, 2)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
