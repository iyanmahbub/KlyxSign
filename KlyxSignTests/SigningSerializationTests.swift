import Foundation
import XCTest
@testable import KlyxSign

final class SigningSerializationTests: XCTestCase {

    func testEmptyEntitlementsAreOmittedInsteadOfEncodedAsEmptyBlobs() throws {
        XCTAssertNil(CMSBuilder.normalizedEntitlements(nil))
        XCTAssertNil(CMSBuilder.normalizedEntitlements([:]))
        XCTAssertNil(try CMSBuilder.encodeXMLEntitlementsBlob([:]))
        XCTAssertNil(CMSBuilder.encodeDEREntitlementsBlob([:]))

        let entitlements: [String: Any] = ["get-task-allow": true]
        XCTAssertEqual(CMSBuilder.normalizedEntitlements(entitlements)?["get-task-allow"] as? Bool, true)
        let xml = try XCTUnwrap(CMSBuilder.encodeXMLEntitlementsBlob(entitlements))
        let der = try XCTUnwrap(CMSBuilder.encodeDEREntitlementsBlob(entitlements))
        XCTAssertEqual(Array(xml.prefix(4)), [0xFA, 0xDE, 0x71, 0x71])
        XCTAssertEqual(Array(der.prefix(4)), [0xFA, 0xDE, 0x71, 0x72])
    }

    func testEmptyEntitlementBlobsDoNotAdvertiseEntitlementSpecialSlots() {
        let resources = Data("resources".utf8)
        let info = Data("info".utf8)
        let codeDirectory = CodeSignerService.buildCodeDirectory(
            machOBytes: Data([0xAA]),
            codeLimit: 1,
            identifier: "org.example.app",
            teamID: "TEAM123456",
            execSegBase: 0,
            execSegLimit: 0,
            isMainExecutable: true,
            infoPlistData: info,
            requirementsBlob: CMSBuilder.emptyRequirementsBlob(),
            codeResourcesData: resources,
            xmlEntitlementsBlob: Data(),
            derEntitlementsBlob: nil
        )
        XCTAssertEqual(readBE32(codeDirectory, at: 24), 3) // -3, -2, -1 only.

        let noResources = CodeSignerService.buildCodeDirectory(
            machOBytes: Data([0xAA]),
            codeLimit: 1,
            identifier: "org.example.framework",
            teamID: "TEAM123456",
            execSegBase: 0,
            execSegLimit: 0,
            isMainExecutable: false,
            infoPlistData: nil,
            requirementsBlob: CMSBuilder.emptyRequirementsBlob(),
            codeResourcesData: nil,
            xmlEntitlementsBlob: nil,
            derEntitlementsBlob: Data()
        )
        XCTAssertEqual(readBE32(noResources, at: 24), 2) // -2 and absent -1.
    }

    private func readBE32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) << 24
            | UInt32(data[offset + 1]) << 16
            | UInt32(data[offset + 2]) << 8
            | UInt32(data[offset + 3])
    }
}
