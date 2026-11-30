//
//  ScreenFactory.swift
//  KlyxSign
//
//  `ScreenFactoryPort` implementation supplying integrated feature screens,
//  camera QR scanning, and document-picker buttons without exposing UIKit or
//  AVFoundation pickers to `Features/`.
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
        AnyView(ContainerRuntimeInspectorView())
    }

    func repositoryScreen() -> AnyView {
        AnyView(CatalogSourcesManagerView())
    }

    func libraryScreen() -> AnyView {
        AnyView(AdHocSigningStudioView())
    }

    func certificatesScreen() -> AnyView {
        AnyView(SigningIdentitiesListView())
    }

    func signingSettingsScreen() -> AnyView {
        AnyView(SigningPreferencesView())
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
