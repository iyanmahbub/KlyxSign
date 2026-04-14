import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class DeliveryRecoveryServiceTests: XCTestCase {
    func testPortExposesOnlyUnresolvedSummariesAndRecordsExplicitCheck() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let ipa = directory.appendingPathComponent("app.ipa")
        try Data("fixture".utf8).write(to: ipa)
        let journal = DeliveryAttemptJournal(fileURL: directory.appendingPathComponent("attempts.json"))
        let service: DeliveryRecoveryPort = DeliveryRecoveryService(journal: journal)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "2.0", ipaURL: ipa, channel: .pairedDevice)
        try journal.transition(attempt.id, to: .devicePending)
        journal.finishInMemory(attempt.id)

        let summaries = try service.unresolvedAttempts()
        XCTAssertEqual(summaries.count, 1)
        XCTAssertEqual(summaries[0].id, attempt.id)
        XCTAssertEqual(summaries[0].channel, .pairedDevice)
        XCTAssertEqual(summaries[0].status, .devicePending)

        try service.recordDeviceCheck(installed: false, attemptID: attempt.id)
        XCTAssertTrue(try service.unresolvedAttempts().isEmpty)
    }
}
