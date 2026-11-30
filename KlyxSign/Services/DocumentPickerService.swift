//
//  DocumentPickerService.swift
//  KlyxSign/Services
//
//  First-party `DocumentPickerPort` adapter presenting `UIDocumentPickerViewController`
//  directly on the active scene window without any third-party picker wrapper.
//

import Foundation
import KlyxShared
import UIKit
import UniformTypeIdentifiers

@MainActor
final class DocumentPickerService: NSObject, DocumentPickerPort, UIDocumentPickerDelegate {

    private var activeCompletion: (([URL]) -> Void)?

    func pick(_ kind: DocumentPickerKind, multiple: Bool, completion: @escaping ([URL]) -> Void) {
        let types: [UTType]
        switch kind {
        case .anyCredentialOrItem:
            types = [.item]
        case .ipaArchive:
            types = [.ipa, .tipa, .archive]
        case .sandboxBackup:
            types = [.klyxAppBackup, .archive, .zip, .data]
        case .vaultBackup:
            let vaultTypes = [UTType(filenameExtension: "klyxbackup"), .data].compactMap { $0 }
            types = vaultTypes.isEmpty ? [.item] : vaultTypes
        }

        guard let presenter = UIApplication.topViewController else {
            completion([])
            return
        }

        activeCompletion = completion
        let controller = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
        controller.allowsMultipleSelection = multiple
        controller.delegate = self
        presenter.present(controller, animated: true)
    }

    nonisolated func documentPicker(_ controller: UIDocumentPickerViewController,
                                    didPickDocumentsAt urls: [URL]) {
        Task { @MainActor in
            let callback = self.activeCompletion
            self.activeCompletion = nil
            callback?(urls)
        }
    }

    nonisolated func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        Task { @MainActor in
            let callback = self.activeCompletion
            self.activeCompletion = nil
            callback?([])
        }
    }
}
