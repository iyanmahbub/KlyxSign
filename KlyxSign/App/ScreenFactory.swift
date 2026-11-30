//
//  ScreenFactory.swift
//  KlyxSign
//
//  `ScreenFactoryPort` implementation. Lives in App/ because it is composition: it is
//  the one file that both names an integrated view and hands it to the feature layer.
//  Document picking is delegated through `DocumentPickerPort` so nothing here calls
//  `Engines/` `FilePicker` directly.
//

import KlyxDesignSystem
import KlyxShared
import SwiftUI

@MainActor
final class ScreenFactory: ScreenFactoryPort {
    private let documentPicker: DocumentPickerPort

    init(documentPicker: DocumentPickerPort) {
        self.documentPicker = documentPicker
    }

    func containersScreen() -> AnyView {
        AnyView(LCAppListView())
    }

    func repositoryScreen() -> AnyView {
        AnyView(SourcesView())
    }

    func libraryScreen() -> AnyView {
        AnyView(LibraryView())
    }

    func certificatesScreen() -> AnyView {
        AnyView(CertificatesView())
    }

    func signingSettingsScreen() -> AnyView {
        AnyView(SettingsView())
    }

    func credentialFilePicker(onPicked: @escaping ([URL]) -> Void) -> AnyView {
        AnyView(CredentialFilePickerButton(picker: documentPicker, onPicked: onPicked))
    }

    func ipaFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView {
        AnyView(IPAFilePickerButton(picker: documentPicker, onPicked: onPicked))
    }

    func sandboxBackupFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView {
        AnyView(SandboxBackupFilePickerButton(picker: documentPicker, onPicked: onPicked))
    }

    func qrScannerScreen(onScanned: @escaping (String) -> Void) -> AnyView {
        AnyView(QRScannerView(onScanned: onScanned))
    }
}

private struct CredentialFilePickerButton: View {
    let picker: DocumentPickerPort
    let onPicked: ([URL]) -> Void

    var body: some View {
        Button {
            picker.pick(.anyCredentialOrItem, multiple: true, completion: onPicked)
        } label: {
            Label("Choose files from Files", systemImage: "folder")
        }
        .buttonStyle(.bordered)
    }
}

private struct IPAFilePickerButton: View {
    let picker: DocumentPickerPort
    let onPicked: (URL) -> Void

    var body: some View {
        Button {
            picker.pick(.ipaArchive, multiple: false) { urls in
                if let picked = urls.first {
                    onPicked(picked)
                }
            }
        } label: {
            Label("Choose Original IPA…", systemImage: "doc.badge.plus")
        }
        .buttonStyle(.borderedProminent)
    }
}

private struct SandboxBackupFilePickerButton: View {
    let picker: DocumentPickerPort
    let onPicked: (URL) -> Void

    var body: some View {
        Button {
            picker.pick(.sandboxBackup, multiple: false) { urls in
                if let picked = urls.first {
                    onPicked(picked)
                }
            }
        } label: {
            Label("Restore App Data", systemImage: "arrow.down.doc.fill")
        }
    }
}
