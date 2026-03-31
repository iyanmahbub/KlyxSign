import Foundation
import XCTest
@testable import KlyxSign

final class SecurityScopedInboxCopyTests: XCTestCase {
    func testImportedIPAIsOverwrittenInApplicationSupportStagingWithoutCreatingDocumentsInbox() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignIPAStaging-\(UUID().uuidString)", isDirectory: true)
        let applicationSupport = root.appendingPathComponent("Application Support", isDirectory: true)
        let stagingDirectory = applicationSupport
            .appendingPathComponent("KlyxSign", isDirectory: true)
            .appendingPathComponent("StagedIPAs", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let providerDirectory = root.appendingPathComponent("provider", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: providerDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let source = providerDirectory.appendingPathComponent("sample.ipa")
        let expectedPayload = Data("replacement IPA bytes".utf8)
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try Data("old staged bytes".utf8).write(
            to: stagingDirectory.appendingPathComponent(source.lastPathComponent),
            options: .atomic
        )
        try expectedPayload.write(to: source)

        let staged = try SecurityScopedInboxCopy.copy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documents
        )

        XCTAssertEqual(staged, stagingDirectory.appendingPathComponent("sample.ipa"))
        XCTAssertEqual(staged.deletingLastPathComponent(), stagingDirectory)
        XCTAssertEqual(try Data(contentsOf: staged), expectedPayload)
        XCTAssertFalse(fileManager.fileExists(atPath: documents.appendingPathComponent("Inbox").path))
        XCTAssertTrue(fileManager.fileExists(atPath: source.path))
    }

    func testFailedCopyLeavesThePreviouslyStagedFileUntouched() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignFailedStage-\(UUID().uuidString)", isDirectory: true)
        let stagingDirectory = root.appendingPathComponent("StagedIPAs", isDirectory: true)
        let providerDirectory = root.appendingPathComponent("provider", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: providerDirectory, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let previous = Data("last known good IPA".utf8)
        let destination = stagingDirectory.appendingPathComponent("sample.ipa")
        try previous.write(to: destination)
        let missingSource = providerDirectory.appendingPathComponent("sample.ipa")

        XCTAssertThrowsError(try SecurityScopedInboxCopy.copy(
            from: missingSource,
            into: stagingDirectory,
            documentsDirectory: root.appendingPathComponent("Documents", isDirectory: true)
        ))
        XCTAssertEqual(try Data(contentsOf: destination), previous)
    }

    func testDistinctHandoffsCanBeStagedWithoutReplacingOneAnother() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignUniqueStage-\(UUID().uuidString)", isDirectory: true)
        let stagingDirectory = root.appendingPathComponent("StagedIPAs", isDirectory: true)
        let providerA = root.appendingPathComponent("provider-a", isDirectory: true)
        let providerB = root.appendingPathComponent("provider-b", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: providerA, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: providerB, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let sourceA = providerA.appendingPathComponent("identity.p12")
        let sourceB = providerB.appendingPathComponent("identity.p12")
        try Data("first identity".utf8).write(to: sourceA)
        try Data("second identity".utf8).write(to: sourceB)

        let stagedA = try SecurityScopedInboxCopy.copy(
            from: sourceA,
            into: stagingDirectory,
            documentsDirectory: root.appendingPathComponent("Documents", isDirectory: true),
            destinationFileName: "identity-a1.p12"
        )
        let stagedB = try SecurityScopedInboxCopy.copy(
            from: sourceB,
            into: stagingDirectory,
            documentsDirectory: root.appendingPathComponent("Documents", isDirectory: true),
            destinationFileName: "identity-b2.p12"
        )

        XCTAssertNotEqual(stagedA, stagedB)
        XCTAssertEqual(try Data(contentsOf: stagedA), Data("first identity".utf8))
        XCTAssertEqual(try Data(contentsOf: stagedB), Data("second identity".utf8))
    }

    func testSuccessfulImportRemovesTheSystemInboxHandoffCopy() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignSystemInbox-\(UUID().uuidString)", isDirectory: true)
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let systemInbox = documents.appendingPathComponent("Inbox", isDirectory: true)
        let stagingDirectory = root
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("KlyxSign", isDirectory: true)
            .appendingPathComponent("StagedIPAs", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: systemInbox, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let source = systemInbox.appendingPathComponent("shared.ipa")
        let expectedPayload = Data("share sheet IPA bytes".utf8)
        try expectedPayload.write(to: source)

        let staged = try SecurityScopedInboxCopy.copy(
            from: source,
            into: stagingDirectory,
            documentsDirectory: documents
        )

        XCTAssertEqual(try Data(contentsOf: staged), expectedPayload)
        XCTAssertFalse(fileManager.fileExists(atPath: source.path))
    }
}
