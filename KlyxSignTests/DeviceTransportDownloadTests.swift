import Foundation
import XCTest
@testable import KlyxSign

@MainActor
final class DeviceTransportDownloadTests: XCTestCase {
    func testOnlyAbsoluteHTTPURLsWithoutCredentialsAreAccepted() throws {
        XCTAssertTrue(DeviceTransportService.isAllowedRemoteURL(try XCTUnwrap(URL(string: "https://cdn.example/app.ipa"))))
        XCTAssertTrue(DeviceTransportService.isAllowedRemoteURL(try XCTUnwrap(URL(string: "http://cdn.example/app.ipa"))))
        XCTAssertFalse(DeviceTransportService.isAllowedRemoteURL(try XCTUnwrap(URL(string: "file:///tmp/app.ipa"))))
        XCTAssertFalse(DeviceTransportService.isAllowedRemoteURL(try XCTUnwrap(URL(string: "https://user:secret@cdn.example/app.ipa"))))
        XCTAssertFalse(DeviceTransportService.isAllowedRemoteURL(try XCTUnwrap(URL(string: "https://cdn.example/app.ipa#fragment"))))
        XCTAssertTrue(URL(string: "https:///app.ipa").map { !DeviceTransportService.isAllowedRemoteURL($0) } ?? true)
    }

    func testHTTPSRedirectCannotDowngradeToCleartext() throws {
        let secure = try XCTUnwrap(URL(string: "https://cdn.example/app.ipa"))
        let httpsTarget = try XCTUnwrap(URL(string: "https://storage.example/app.ipa"))
        let httpTarget = try XCTUnwrap(URL(string: "http://storage.example/app.ipa"))

        XCTAssertTrue(DeviceTransportService.permitsRedirect(from: secure, to: httpsTarget))
        XCTAssertFalse(DeviceTransportService.permitsRedirect(from: secure, to: httpTarget))
        XCTAssertTrue(DeviceTransportService.permitsRedirect(from: httpTarget, to: httpsTarget))
    }

    func testDownloadIntegrityHashIsNormalizedAndRejectsMalformedValues() {
        let sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        XCTAssertTrue(DeviceTransportService.matchesSHA256(expected: sha256, actual: sha256))
        XCTAssertTrue(DeviceTransportService.matchesSHA256(expected: "SHA256:\(sha256.uppercased())", actual: sha256))
        XCTAssertFalse(DeviceTransportService.matchesSHA256(expected: "deadbeef", actual: sha256))
        XCTAssertFalse(DeviceTransportService.matchesSHA256(expected: "\(sha256)sha256:", actual: sha256))
        XCTAssertFalse(DeviceTransportService.matchesSHA256(expected: String(repeating: "z", count: 64), actual: sha256))
    }

    func testDownloadIntegrityStoreVerifiesBeforeContentAddressedStaging() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignDownloadIntegrity-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("StagedIPAs", isDirectory: true)
        let source = root.appendingPathComponent("incoming.tmp")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data([0x50, 0x4b, 0x03, 0x04, 0x09, 0x08, 0x07])
        try payload.write(to: source)
        let digest = try ArchiveSnapshot.sha256(of: source).map { String(format: "%02x", $0) }.joined()
        let store = DownloadIntegrityStore(stagingDirectory: staging)

        do {
            _ = try await store.verifyAndStore(source, expectedSHA256: String(repeating: "0", count: 64))
            XCTFail("A mismatched publisher digest must not reach staging.")
        } catch TransportError.checksumMismatch(let expected, _) {
            XCTAssertEqual(expected, String(repeating: "0", count: 64))
        }
        XCTAssertTrue(fileManager.fileExists(atPath: source.path))
        XCTAssertFalse(fileManager.fileExists(atPath: staging.path))

        let staged = try await store.verifyAndStore(source, expectedSHA256: "SHA256:\(digest.uppercased())")
        XCTAssertEqual(staged.lastPathComponent, "\(digest).ipa")
        XCTAssertEqual(try Data(contentsOf: staged), payload)
        XCTAssertFalse(fileManager.fileExists(atPath: source.path))
    }

    func testCorruptContentAddressedCacheIsQuarantinedBeforeReplacement() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KlyxSignCorruptCache-\(UUID().uuidString)", isDirectory: true)
        let staging = root.appendingPathComponent("StagedIPAs", isDirectory: true)
        let source = root.appendingPathComponent("incoming.tmp")
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: root) }

        let payload = Data([0x50, 0x4b, 0x03, 0x04, 0x01, 0x02])
        try payload.write(to: source)
        let digest = try ArchiveSnapshot.sha256(of: source).map { String(format: "%02x", $0) }.joined()
        let destination = staging.appendingPathComponent("\(digest).ipa")
        try Data("corrupt cache".utf8).write(to: destination)

        let store = DownloadIntegrityStore(stagingDirectory: staging)
        let staged = try await store.verifyAndStore(source, expectedSHA256: digest)

        XCTAssertEqual(try Data(contentsOf: staged), payload)
        XCTAssertTrue(fileManager.fileExists(atPath: destination.appendingPathExtension("corrupt").path))
    }

    func testDownloadSizeAndZIPHeaderBounds() {
        XCTAssertTrue(DeviceTransportService.isValidDownloadSize(1))
        XCTAssertTrue(DeviceTransportService.isValidDownloadSize(DeviceTransportService.maximumDownloadedIPABytes))
        XCTAssertFalse(DeviceTransportService.isValidDownloadSize(0))
        XCTAssertFalse(DeviceTransportService.isValidDownloadSize(-1))
        XCTAssertFalse(DeviceTransportService.isValidDownloadSize(DeviceTransportService.maximumDownloadedIPABytes + 1))
        XCTAssertTrue(DeviceTransportService.hasIPAArchiveHeader(Data([0x50, 0x4b, 0x03, 0x04])))
        XCTAssertFalse(DeviceTransportService.hasIPAArchiveHeader(Data([0x00, 0x01, 0x02, 0x03])))
        XCTAssertFalse(DeviceTransportService.hasIPAArchiveHeader(Data([0x50, 0x4b])))
    }
}
