//
//  ScreenFactory.swift
//  KlyxSign
//
//  `ScreenFactoryPort` implementation. Lives in App/ because it is composition: it is
//  the one file that both names a vendored view and hands it to the feature layer.
//
//  WHY THE EMBEDS ARE HERE AND NOT IN Features/
//  -------------------------------------------
//  LCAppListView, SourcesView, LibraryView, CertificatesView and SettingsView are
//  upstream SwiftUI that read their state from `@EnvironmentObject` (AppState,
//  DataManager.shared.model, LCAppSortManager, CertificateImportCoordinator, …). That
//  is a genuine dependency on the engines: the views cannot be described as data, and
//  there is no API to "render an upstream view" other than to reference it.
//
//  Options considered:
//    * Reference them from Features/Tab.swift — simplest, and what this project did
//      before. Rejected: it puts engine symbols inside the layer the architecture rule
//      is about, so the rule becomes unenforceable and the boundary test has to carry
//      an ever-growing allowlist.
//    * Wrap each one in a small `UIViewControllerRepresentable` shim inside Services/.
//      Rejected: the views are SwiftUI, not UIKit, so a representable would need a
//      UIHostingController *and* a hand-copied run of the environment chain, which
//      duplicates KlyxRootView's injection and would silently drop a future
//      @EnvironmentObject that upstream adds.
//    * Hand back `AnyView` from a factory (chosen). One type-erased view per screen
//      isolates the reference here, keeps the environment chain in exactly one place,
//      and lets the boundary check be a plain grep over Features/.
//
//  The environment is injected once, at the root (KlyxRootView). This factory therefore
//  returns views that *expect* it; it does not set it up, so a feature cannot
//  accidentally build a screen with a half-populated environment.
//

import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class ScreenFactory: ScreenFactoryPort {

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
        AnyView(CredentialFilePickerButton(onPicked: onPicked))
    }

    func ipaFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView {
        AnyView(IPAFilePickerButton(onPicked: onPicked))
    }

    func sandboxBackupFilePicker(onPicked: @escaping (URL) -> Void) -> AnyView {
        AnyView(SandboxBackupFilePickerButton(onPicked: onPicked))
    }
}

private struct CredentialFilePickerButton: View {
    let onPicked: ([URL]) -> Void

    var body: some View {
        Button {
            FilePicker.shared.pick([.item], multiple: true, completion: onPicked)
        } label: {
            Label("Choose files from Files", systemImage: "folder")
        }
        .buttonStyle(.bordered)
    }
}

private struct IPAFilePickerButton: View {
    let onPicked: (URL) -> Void

    var body: some View {
        Button {
            let ipaTypes = [UTType(filenameExtension: "ipa"), UTType(filenameExtension: "tipa"), .archive]
                .compactMap { $0 }
            FilePicker.shared.pick(ipaTypes.isEmpty ? [.item] : ipaTypes, multiple: false) { urls in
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
    let onPicked: (URL) -> Void

    var body: some View {
        Button {
            let backupTypes = [
                UTType.klyxAppBackup,
                UTType(filenameExtension: "klyxappbackup"),
                .archive,
                .zip,
                .data
            ].compactMap { $0 }
            FilePicker.shared.pick(backupTypes, multiple: false) { urls in
                if let picked = urls.first {
                    onPicked(picked)
                }
            }
        } label: {
            Label("Restore App Data", systemImage: "arrow.down.doc.fill")
        }
    }
}
