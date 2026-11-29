import XCTest
@testable import KlyxSign

@MainActor
final class CertificateSyncServiceTests: XCTestCase {
    private let keys = [
        "LCCertificateData",
        "LCCertificatePassword",
        "LCCertificateDER",
        "LCCertificateKeyTag",
    ]

    func testImportedP12SyncWritesOnlyToAppGroupAndClearsAppleIDValues() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let engine = try XCTUnwrap(fixture.engineDefaults)
        seedAllKeys(in: engine)
        seedAllKeys(in: fixture.standardDefaults)

        let id = UUID()
        let p12 = Data([0x30, 0x82, 0x01])
        XCTAssertTrue(fixture.service.sync(material: .p12(data: p12, password: "secret"),
                                           certificateID: id))

        XCTAssertEqual(engine.data(forKey: "LCCertificateData"), p12)
        XCTAssertEqual(engine.string(forKey: "LCCertificatePassword"), "secret")
        XCTAssertNil(engine.object(forKey: "LCCertificateDER"))
        XCTAssertNil(engine.object(forKey: "LCCertificateKeyTag"))
        assertNoCertificateMaterial(in: fixture.standardDefaults)
        XCTAssertTrue(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastSyncedID, id)
        XCTAssertNil(fixture.service.lastError)
    }

    func testAppleIDSyncWritesDERAndKeyTagAndClearsP12Values() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let engine = try XCTUnwrap(fixture.engineDefaults)
        seedAllKeys(in: engine)
        seedAllKeys(in: fixture.standardDefaults)

        let id = UUID()
        let der = Data([0x30, 0x05, 0x02])
        let tag = Data("test.key.tag".utf8)
        XCTAssertTrue(fixture.service.sync(material: .appleID(der: der, keyTag: tag),
                                           certificateID: id))

        XCTAssertEqual(engine.data(forKey: "LCCertificateDER"), der)
        XCTAssertEqual(engine.data(forKey: "LCCertificateKeyTag"), tag)
        XCTAssertNil(engine.object(forKey: "LCCertificateData"))
        XCTAssertNil(engine.object(forKey: "LCCertificatePassword"))
        assertNoCertificateMaterial(in: fixture.standardDefaults)
        XCTAssertTrue(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastSyncedID, id)
    }

    func testMissingResolvedIdentityClearsStaleMaterialAndReportsFailure() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let engine = try XCTUnwrap(fixture.engineDefaults)
        seedAllKeys(in: engine)
        seedAllKeys(in: fixture.standardDefaults)

        XCTAssertFalse(fixture.service.sync(
            material: nil,
            certificateID: UUID(),
            unavailableMessage: "The Apple ID certificate or its private key is unavailable."
        ))

        assertNoCertificateMaterial(in: engine)
        assertNoCertificateMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertNil(fixture.service.lastSyncDate)
        XCTAssertEqual(fixture.service.lastError,
                       "The Apple ID certificate or its private key is unavailable.")
    }

    func testEmptyAppleIDKeyTagIsRejectedAndClearsExistingIdentity() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let engine = try XCTUnwrap(fixture.engineDefaults)
        engine.set(Data([1]), forKey: "LCCertificateDER")
        engine.set(Data([2]), forKey: "LCCertificateKeyTag")

        XCTAssertFalse(fixture.service.sync(material: .appleID(der: Data([3]), keyTag: Data()),
                                            certificateID: UUID()))

        assertNoCertificateMaterial(in: engine)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastError, "The Apple ID certificate or its key tag is empty.")
    }

    func testUnavailableAppGroupFailsClosedAndRemovesLegacyStandardValues() throws {
        let fixture = try makeFixture(includeEngineDefaults: false)
        defer { fixture.cleanUp() }
        seedAllKeys(in: fixture.standardDefaults)

        XCTAssertFalse(fixture.service.sync(material: .p12(data: Data([1]), password: "secret"),
                                            certificateID: UUID()))

        assertNoCertificateMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertTrue(fixture.service.lastError?.contains("app group") == true)
    }

    func testClearRemovesAllCertificateFormatsFromBothSuites() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        let engine = try XCTUnwrap(fixture.engineDefaults)
        seedAllKeys(in: engine)
        seedAllKeys(in: fixture.standardDefaults)

        fixture.service.clear()

        assertNoCertificateMaterial(in: engine)
        assertNoCertificateMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertNil(fixture.service.lastSyncDate)
        XCTAssertNil(fixture.service.lastError)
    }

    private struct Fixture {
        let service: CertificateSyncService
        let engineDefaults: UserDefaults?
        let standardDefaults: UserDefaults
        let suiteNames: [String]

        func cleanUp() {
            for suite in suiteNames {
                UserDefaults.standard.removePersistentDomain(forName: suite)
            }
        }
    }

    private func makeFixture(includeEngineDefaults: Bool = true) throws -> Fixture {
        let suffix = UUID().uuidString
        let engineSuite = "CertificateSyncServiceTests.engine.\(suffix)"
        let standardSuite = "CertificateSyncServiceTests.standard.\(suffix)"
        let engineDefaults = includeEngineDefaults ? UserDefaults(suiteName: engineSuite) : nil
        guard let standardDefaults = UserDefaults(suiteName: standardSuite) else {
            throw NSError(domain: "CertificateSyncServiceTests", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Could not create isolated defaults suite"])
        }
        let service = CertificateSyncService(engineDefaults: engineDefaults,
                                             standardDefaults: standardDefaults)
        return Fixture(service: service,
                       engineDefaults: engineDefaults,
                       standardDefaults: standardDefaults,
                       suiteNames: [engineSuite, standardSuite])
    }

    private func seedAllKeys(in defaults: UserDefaults) {
        defaults.set(Data([0x01]), forKey: "LCCertificateData")
        defaults.set("old-password", forKey: "LCCertificatePassword")
        defaults.set(Data([0x02]), forKey: "LCCertificateDER")
        defaults.set(Data([0x03]), forKey: "LCCertificateKeyTag")
    }

    private func assertNoCertificateMaterial(in defaults: UserDefaults,
                                             file: StaticString = #filePath,
                                             line: UInt = #line) {
        for key in keys {
            XCTAssertNil(defaults.object(forKey: key), "Unexpected value for \(key)",
                         file: file, line: line)
        }
    }
}
