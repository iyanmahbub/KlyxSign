import Foundation
import XCTest
@testable import KlyxSign

@MainActor
final class DeliveryAttemptJournalTests: XCTestCase {
    private var directory = FileManager.default.temporaryDirectory
    private var storeURL = FileManager.default.temporaryDirectory
    private var ipaURL = FileManager.default.temporaryDirectory

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        storeURL = directory.appendingPathComponent("attempts.json")
        ipaURL = directory.appendingPathComponent("signed.ipa")
        try Data("signed test archive".utf8).write(to: ipaURL)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    func testAttemptPersistsOnlyNonSecretDeliveryMetadataAndNeedsReconciliation() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)
        try journal.transition(attempt.id, to: .devicePending)
        try journal.transition(attempt.id, to: .outcomeUnknown)

        let reloaded = DeliveryAttemptJournal(fileURL: storeURL)
        let unresolved = try reloaded.attemptsNeedingReconciliation()
        XCTAssertEqual(unresolved.count, 1)
        XCTAssertEqual(unresolved[0].id, attempt.id)
        XCTAssertEqual(unresolved[0].status, .outcomeUnknown)
        XCTAssertEqual(unresolved[0].ipaSHA256.count, 64)

        let persisted = try String(contentsOf: storeURL, encoding: .utf8)
        XCTAssertFalse(persisted.localizedCaseInsensitiveContains("password"))
        XCTAssertFalse(persisted.localizedCaseInsensitiveContains("pairing"))
        XCTAssertFalse(persisted.localizedCaseInsensitiveContains("token"))
    }

    func testActiveInstallIsNotPresentedAsARecoveryWarningUntilItReturns() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)
        try journal.transition(attempt.id, to: .devicePending)

        XCTAssertTrue(try journal.attemptsNeedingReconciliation().isEmpty)
        journal.finishInMemory(attempt.id)
        XCTAssertEqual(try journal.attemptsNeedingReconciliation().map(\.id), [attempt.id])
    }

    func testTransportReportedRequiresManualDeviceCheck() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .overTheAir)
        try journal.transition(attempt.id, to: .transportReported)
        journal.finishInMemory(attempt.id)

        XCTAssertEqual(try journal.attemptsNeedingReconciliation().map(\.id), [attempt.id])
        try journal.recordDeviceCheck(true, for: attempt.id)
        XCTAssertTrue(try journal.attemptsNeedingReconciliation().isEmpty)
        XCTAssertEqual(try journal.allAttempts().first?.status, .confirmedInstalled)
    }

    func testUserCanRecordNotInstalledWithoutStartingARetry() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)
        try journal.transition(attempt.id, to: .devicePending)
        journal.finishInMemory(attempt.id)
        try journal.recordDeviceCheck(false, for: attempt.id)

        XCTAssertTrue(try journal.attemptsNeedingReconciliation().isEmpty)
        XCTAssertEqual(try journal.allAttempts().first?.status, .confirmedNotInstalled)
    }

    func testInvalidStateTransitionIsRejected() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let attempt = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)
        try journal.transition(attempt.id, to: .failedBeforeDispatch)

        XCTAssertThrowsError(try journal.transition(attempt.id, to: .outcomeUnknown))
        XCTAssertEqual(try journal.allAttempts().first?.status, .failedBeforeDispatch)
    }

    func testChangedArchiveGetsDifferentReceipt() throws {
        let journal = DeliveryAttemptJournal(fileURL: storeURL)
        let first = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)
        try Data("different archive".utf8).write(to: ipaURL)
        let second = try journal.begin(bundleID: "org.example.app", version: "1.2", ipaURL: ipaURL, channel: .pairedDevice)

        XCTAssertNotEqual(first.ipaSHA256, second.ipaSHA256)
    }
}
