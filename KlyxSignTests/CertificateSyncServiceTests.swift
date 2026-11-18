import Foundation
import XCTest
@testable import KlyxSign

@MainActor
final class CertificateSyncServiceTests: XCTestCase {
    private let legacyKeys = [
        "KlyxCertificateData",
        "KlyxCertificatePassword",
        "KlyxCertificateDER",
        "KlyxCertificateKeyTag"
    ]

    func testImportedP12SyncStoresOneKeychainRecordAndClearsLegacyDefaults() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        seedLegacyMaterial(in: fixture.engineDefaults)
        seedLegacyMaterial(in: fixture.standardDefaults)

        let id = UUID()
        let p12 = Data([0x30, 0x82, 0x01])
        XCTAssertTrue(fixture.service.sync(material: .p12(data: p12, password: "secret"),
                                           certificateID: id))

        let record = try XCTUnwrap(fixture.materialStore.record())
        XCTAssertEqual(record["formatVersion"] as? Int, 1)
        XCTAssertEqual(record["KlyxCertificateData"] as? Data, p12)
        XCTAssertEqual(record["KlyxCertificatePassword"] as? String, "secret")
        XCTAssertNil(record["KlyxCertificateDER"])
        XCTAssertNil(record["KlyxCertificateKeyTag"])
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertTrue(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastSyncedID, id)
        XCTAssertNil(fixture.service.lastError)
    }

    func testAppleIDSyncStoresDERAndKeyTagAndClearsP12Material() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        seedLegacyMaterial(in: fixture.engineDefaults)
        seedLegacyMaterial(in: fixture.standardDefaults)

        let id = UUID()
        let der = Data([0x30, 0x05, 0x02])
        let tag = Data("test.key.tag".utf8)
        XCTAssertTrue(fixture.service.sync(material: .appleID(der: der, keyTag: tag),
                                           certificateID: id))

        let record = try XCTUnwrap(fixture.materialStore.record())
        XCTAssertEqual(record["KlyxCertificateDER"] as? Data, der)
        XCTAssertEqual(record["KlyxCertificateKeyTag"] as? Data, tag)
        XCTAssertNil(record["KlyxCertificateData"])
        XCTAssertNil(record["KlyxCertificatePassword"])
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertTrue(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastSyncedID, id)
    }

    func testMissingResolvedIdentityClearsKeychainAndLegacyMaterial() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        fixture.materialStore.data = Data([1, 2, 3])
        seedLegacyMaterial(in: fixture.engineDefaults)
        seedLegacyMaterial(in: fixture.standardDefaults)

        XCTAssertFalse(fixture.service.sync(
            material: nil,
            certificateID: UUID(),
            unavailableMessage: "The Apple ID certificate or its private key is unavailable."
        ))

        XCTAssertNil(fixture.materialStore.data)
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertNil(fixture.service.lastSyncDate)
        XCTAssertEqual(fixture.service.lastError,
                       "The Apple ID certificate or its private key is unavailable.")
    }

    func testEmptyAppleIDKeyTagIsRejectedAndClearsExistingIdentity() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        fixture.materialStore.data = Data([1, 2, 3])
        seedLegacyMaterial(in: fixture.engineDefaults)

        XCTAssertFalse(fixture.service.sync(material: .appleID(der: Data([3]), keyTag: Data()),
                                            certificateID: UUID()))

        XCTAssertNil(fixture.materialStore.data)
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertEqual(fixture.service.lastError, "The Apple ID certificate or its key tag is empty.")
    }

    func testKeychainWriteFailureFailsClosedAndRemovesLegacyCopies() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        seedLegacyMaterial(in: fixture.engineDefaults)
        seedLegacyMaterial(in: fixture.standardDefaults)
        fixture.materialStore.failWrites = true

        XCTAssertFalse(fixture.service.sync(material: .p12(data: Data([1]), password: "secret"),
                                            certificateID: UUID()))

        XCTAssertNil(fixture.materialStore.data)
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertTrue(fixture.service.lastError?.contains("securely store") == true)
    }

    func testSyncDoesNotRequireAnAppGroupSuite() throws {
        let fixture = try makeFixture(includeEngineDefaults: false)
        defer { fixture.cleanUp() }
        seedLegacyMaterial(in: fixture.standardDefaults)

        XCTAssertTrue(fixture.service.sync(material: .p12(data: Data([1]), password: "secret"),
                                           certificateID: UUID()))

        XCTAssertNotNil(try fixture.materialStore.record())
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertTrue(fixture.service.enginesHaveCertificate)
    }

    func testClearRemovesKeychainRecordAndLegacyMaterialFromBothSuites() throws {
        let fixture = try makeFixture()
        defer { fixture.cleanUp() }
        fixture.materialStore.data = Data([1, 2, 3])
        seedLegacyMaterial(in: fixture.engineDefaults)
        seedLegacyMaterial(in: fixture.standardDefaults)

        fixture.service.clear()

        XCTAssertNil(fixture.materialStore.data)
        assertNoLegacyMaterial(in: fixture.engineDefaults)
        assertNoLegacyMaterial(in: fixture.standardDefaults)
        XCTAssertFalse(fixture.service.enginesHaveCertificate)
        XCTAssertNil(fixture.service.lastSyncedID)
        XCTAssertNil(fixture.service.lastSyncDate)
        XCTAssertNil(fixture.service.lastError)
    }

    private final class MemoryCredentialMaterialStore: EngineCredentialMaterialStore {
        var data: Data?
        var failWrites = false

        func load() throws -> Data? { data }

        func store(_ data: Data) throws {
            guard !failWrites else {
                throw NSError(domain: "CertificateSyncServiceTests", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "simulated Keychain failure"])
            }
            self.data = data
        }

        func clear() throws { data = nil }

        func record() throws -> [String: Any]? {
            guard let data else { return nil }
            return try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        }
    }

    private struct Fixture {
        let service: CertificateSyncService
        let materialStore: MemoryCredentialMaterialStore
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
        let materialStore = MemoryCredentialMaterialStore()
        let service = CertificateSyncService(engineDefaults: engineDefaults,
                                             standardDefaults: standardDefaults,
                                             materialStore: materialStore)
        return Fixture(service: service,
                       materialStore: materialStore,
                       engineDefaults: engineDefaults,
                       standardDefaults: standardDefaults,
                       suiteNames: [engineSuite, standardSuite])
    }

    private func seedLegacyMaterial(in defaults: UserDefaults?) {
        defaults?.set(Data([0x01]), forKey: "KlyxCertificateData")
        defaults?.set("old-password", forKey: "KlyxCertificatePassword")
        defaults?.set(Data([0x02]), forKey: "KlyxCertificateDER")
        defaults?.set(Data([0x03]), forKey: "KlyxCertificateKeyTag")
    }

    private func assertNoLegacyMaterial(in defaults: UserDefaults?,
                                        file: StaticString = #filePath,
                                        line: UInt = #line) {
        guard let defaults else { return }
        for key in legacyKeys {
            XCTAssertNil(defaults.object(forKey: key), "Unexpected legacy value for \(key)",
                         file: file, line: line)
        }
    }
}
