//
//  LibraryService.swift
//  KlyxSign/Storage
//
//  `LibraryPort` over the signer's signed-app list.
//
//  Storage, not Services: it mutates persisted state and returns nothing but value
//  types. The `signed` array lives in AppState and is written by `save()` to
//  Paths.stateFile; there is deliberately no second persistence layer here.
//

import Foundation

@MainActor
final class LibraryService: LibraryPort {

    private var state: AppState { AppState.shared }

    func apps() -> [SignedAppSummary] {
        state.signed.map {
            SignedAppSummary(id: $0.id.uuidString,
                             name: $0.name,
                             bundleID: $0.bundleID,
                             version: $0.version,
                             signedAt: $0.signedAt)
        }
    }

    func remove(_ id: String) throws {
        guard let uuid = UUID(uuidString: id),
              let index = state.signed.firstIndex(where: { $0.id == uuid }) else {
            throw LibraryError.notFound(id)
        }
        // `deleteSigned` owns removal end to end: the .ipa on disk, the container
        // data and the pending expiry notification all die with the record.
        // Removing only from `state.signed` (the earlier behaviour) leaked all
        // three compared to the vendored screen's own remove path.
        state.deleteSigned(state.signed[index])
    }
}

enum LibraryError: LocalizedError {
    case notFound(String)

    var errorDescription: String? {
        switch self {
        case .notFound(let id):
            return "No signed app with id \(id). It may have been removed already."
        }
    }
}
