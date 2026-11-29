import XCTest
@testable import KlyxSign

final class SecurityScopedInboxCopyTests: XCTestCase {
    func testCoordinatedCopyStagesExternalFileIntoInbox() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignInboxCopy-\(UUID().uuidString)", isDirectory: true)
        let sourceDirectory = root.appendingPathComponent("provider", isDirectory: true)
        let inbox = root.appendingPathComponent("Inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let source = sourceDirectory.appendingPathComponent("sample.klyxbackup")
        let payload = Data("coordinated provider bytes".utf8)
        try payload.write(to: source)

        let staged = try SecurityScopedInboxCopy.copy(from: source, into: inbox)

        XCTAssertEqual(staged.deletingLastPathComponent(), inbox)
        XCTAssertEqual(staged.pathExtension, "klyxbackup")
        XCTAssertNotEqual(staged.lastPathComponent, source.lastPathComponent)
        XCTAssertEqual(try Data(contentsOf: staged), payload)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }
}
