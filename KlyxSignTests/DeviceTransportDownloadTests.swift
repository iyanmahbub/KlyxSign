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
