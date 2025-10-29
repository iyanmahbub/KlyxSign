import CryptoKit
import Foundation
import KlyxShared

/// Durable, non-secret record of a Home Screen delivery attempt. A completed
/// transport call is deliberately not represented as an installed-app receipt.
@MainActor
final class DeliveryAttemptJournal {
    static let shared = DeliveryAttemptJournal()

    enum Channel: String, Codable {
        case pairedDevice
        case overTheAir
    }

    enum Status: String, Codable {
        case preparing
        case devicePending
        case awaitingUserConfirmation
        case transportReported
        case outcomeUnknown
        case failedBeforeDispatch
        case confirmedInstalled
        case confirmedNotInstalled

        var needsUserReconciliation: Bool {
            switch self {
            case .preparing, .devicePending, .awaitingUserConfirmation, .transportReported, .outcomeUnknown:
                return true
            case .failedBeforeDispatch, .confirmedInstalled, .confirmedNotInstalled:
                return false
            }
        }
    }

    struct Attempt: Codable, Equatable, Identifiable {
        let id: UUID
        let createdAt: Date
        let bundleID: String
        let version: String
        let ipaSHA256: String
        let channel: Channel
        var status: Status
    }

    private let fileURL: URL
    private let maximumRecords = 100
    private var inFlightAttempts = Set<UUID>()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileURL: URL = KlyxPaths.support.appendingPathComponent("delivery-attempts.json")) {
        self.fileURL = fileURL
        self.encoder = JSONEncoder()
        self.decoder = JSONDecoder()
        encoder.outputFormatting = [.sortedKeys]
    }

    func begin(bundleID: String, version: String, ipaURL: URL, channel: Channel) throws -> Attempt {
        guard !bundleID.isEmpty, bundleID.utf8.count <= 255,
              ipaURL.isFileURL,
              try ipaURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw JournalError.invalidArtifact
        }
        let attempt = Attempt(id: UUID(), createdAt: Date(), bundleID: bundleID, version: version,
                              ipaSHA256: try Self.sha256(of: ipaURL), channel: channel, status: .preparing)
        let all = try load()
        let unresolved = all.filter { $0.status.needsUserReconciliation }
        guard unresolved.count < maximumRecords else { throw JournalError.tooManyUnresolvedAttempts }
        let terminal = all.filter { !$0.status.needsUserReconciliation }
        let retained = Array(terminal.prefix(maximumRecords - unresolved.count - 1))
        try save([attempt] + unresolved + retained)
        inFlightAttempts.insert(attempt.id)
        return attempt
    }

    func transition(_ id: UUID, to next: Status) throws {
        var all = try load()
        guard let index = all.firstIndex(where: { $0.id == id }) else { throw JournalError.attemptNotFound }
        let current = all[index].status
        guard Self.allowedTransitions[current, default: []].contains(next) else {
            throw JournalError.invalidTransition
        }
        all[index].status = next
        try save(all)
    }

    func attemptsNeedingReconciliation() throws -> [Attempt] {
        try load().filter { $0.status.needsUserReconciliation && !inFlightAttempts.contains($0.id) }
    }

    func allAttempts() throws -> [Attempt] { try load() }

    func finishInMemory(_ id: UUID) {
        inFlightAttempts.remove(id)
    }

    func recordDeviceCheck(_ installed: Bool, for id: UUID) throws {
        try transition(id, to: installed ? .confirmedInstalled : .confirmedNotInstalled)
    }

    private func load() throws -> [Attempt] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        do {
            let data = try Data(contentsOf: fileURL)
            guard data.count <= 256 * 1024 else { throw JournalError.invalidStore }
            return try decoder.decode([Attempt].self, from: data)
        } catch let error as JournalError {
            throw error
        } catch {
            throw JournalError.invalidStore
        }
    }

    private func save(_ attempts: [Attempt]) throws {
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try encoder.encode(attempts)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            throw JournalError.persistenceFailed
        }
    }

    private static let allowedTransitions: [Status: Set<Status>] = [
        .preparing: [.devicePending, .awaitingUserConfirmation, .transportReported, .outcomeUnknown, .failedBeforeDispatch,
                     .confirmedInstalled, .confirmedNotInstalled],
        .devicePending: [.transportReported, .outcomeUnknown, .failedBeforeDispatch, .confirmedInstalled, .confirmedNotInstalled],
        .awaitingUserConfirmation: [.outcomeUnknown, .transportReported, .confirmedInstalled, .confirmedNotInstalled],
        .transportReported: [.confirmedInstalled, .confirmedNotInstalled],
        .outcomeUnknown: [.transportReported, .confirmedInstalled, .confirmedNotInstalled]
    ]

    private static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    enum JournalError: LocalizedError {
        case invalidArtifact
        case invalidStore
        case persistenceFailed
        case tooManyUnresolvedAttempts
        case attemptNotFound
        case invalidTransition

        var errorDescription: String? {
            switch self {
            case .invalidArtifact: return "The signed IPA is unavailable for delivery tracking."
            case .invalidStore: return "The saved delivery history is damaged and could not be read."
            case .persistenceFailed: return "Could not safely save delivery status. No installation was started."
            case .tooManyUnresolvedAttempts: return "Delivery history has too many unresolved attempts. Check earlier device results before starting another install."
            case .attemptNotFound: return "The delivery attempt is no longer in the local history."
            case .invalidTransition: return "The delivery status change is not valid."
            }
        }
    }
}
