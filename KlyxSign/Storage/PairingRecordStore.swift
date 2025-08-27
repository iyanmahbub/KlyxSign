import Foundation

/// Secures the RPPairing record produced by the existing on-device pairing host.
/// The engine owns the pairing protocol and file format; this adapter owns KlyxSign's
/// at-rest policy and never exposes the record bytes to a Feature.
@MainActor
final class PairingRecordStore {
    let url: URL

    init(url: URL) {
        self.url = url
    }

    var containsRecord: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    var isProtected: Bool {
        guard containsRecord,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let protection = attributes[.protectionKey] as? FileProtectionType else {
            return false
        }
        return protection == .complete
    }

    /// Requires device unlock to read the record. This is stricter than the engine's
    /// first-unlock default and prevents a pairing record being used while the phone
    /// is locked after a reboot.
    func protectExistingRecord() throws {
        guard containsRecord else { throw PairingRecordStoreError.missingRecord }
        do {
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.complete],
                ofItemAtPath: url.path
            )
        } catch {
            throw PairingRecordStoreError.protectionFailed(error.localizedDescription)
        }
        guard isProtected else {
            throw PairingRecordStoreError.protectionFailed("The system did not apply complete file protection.")
        }
    }

    func removeRecord() throws {
        guard containsRecord else { return }
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            throw PairingRecordStoreError.removalFailed(error.localizedDescription)
        }
    }
}

enum PairingRecordStoreError: LocalizedError, Equatable {
    case missingRecord
    case protectionFailed(String)
    case removalFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingRecord:
            return "The pairing host finished without writing a pairing record."
        case .protectionFailed(let detail):
            return "Complete file protection could not be applied: \(detail)"
        case .removalFailed(let detail):
            return "KlyxSign could not remove the pairing record: \(detail)"
        }
    }
}
