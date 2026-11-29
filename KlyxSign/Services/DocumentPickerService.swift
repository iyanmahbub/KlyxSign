//
//  DocumentPickerService.swift
//  KlyxSign/Services
//
//  `DocumentPickerPort` adapter wrapping `Engines/` `FilePicker` so `App/`
//  composition and `Features/` views never call `FilePicker.shared` directly.
//

import Foundation
import KlyxShared
import UniformTypeIdentifiers

@MainActor
final class DocumentPickerService: DocumentPickerPort {
    func pick(_ kind: DocumentPickerKind, multiple: Bool, completion: @escaping ([URL]) -> Void) {
        let types: [UTType]
        switch kind {
        case .anyCredentialOrItem:
            types = [.item]
        case .ipaArchive:
            let ipaTypes = [UTType(filenameExtension: "ipa"), UTType(filenameExtension: "tipa"), .archive]
                .compactMap { $0 }
            types = ipaTypes.isEmpty ? [.item] : ipaTypes
        case .sandboxBackup:
            let backupTypes = [
                UTType.klyxAppBackup,
                UTType(filenameExtension: "klyxappbackup"),
                .archive,
                .zip,
                .data
            ].compactMap { $0 }
            types = backupTypes.isEmpty ? [.item] : backupTypes
        case .vaultBackup:
            let vaultTypes = [UTType(filenameExtension: "klyxbackup"), .data].compactMap { $0 }
            types = vaultTypes.isEmpty ? [.item] : vaultTypes
        }
        FilePicker.shared.pick(types, multiple: multiple, completion: completion)
    }
}
