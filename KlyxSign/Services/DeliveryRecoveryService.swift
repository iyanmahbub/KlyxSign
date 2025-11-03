import Foundation
import KlyxShared

@MainActor
final class DeliveryRecoveryService: DeliveryRecoveryPort {
    static let shared = DeliveryRecoveryService(journal: .shared)

    private let journal: DeliveryAttemptJournal

    init(journal: DeliveryAttemptJournal) {
        self.journal = journal
    }

    func unresolvedAttempts() throws -> [DeliveryAttemptSummary] {
        try journal.attemptsNeedingReconciliation().compactMap { attempt in
            guard let channel = DeliveryAttemptChannel(rawValue: attempt.channel.rawValue),
                  let status = DeliveryAttemptStatus(rawValue: attempt.status.rawValue) else { return nil }
            return DeliveryAttemptSummary(id: attempt.id,
                                          createdAt: attempt.createdAt,
                                          bundleID: attempt.bundleID,
                                          version: attempt.version,
                                          ipaSHA256: attempt.ipaSHA256,
                                          channel: channel,
                                          status: status)
        }
    }

    func recordDeviceCheck(installed: Bool, attemptID: UUID) throws {
        try journal.recordDeviceCheck(installed, for: attemptID)
    }
}
