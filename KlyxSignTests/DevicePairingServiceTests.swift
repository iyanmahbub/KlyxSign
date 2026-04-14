import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class DevicePairingServiceTests: XCTestCase {
    func testPairingCodeMustContainExactlySixASCIIDigits() {
        XCTAssertTrue(DevicePairingService.isSixDigitPairingCode("004281"))
        XCTAssertFalse(DevicePairingService.isSixDigitPairingCode("4281"))
        XCTAssertFalse(DevicePairingService.isSixDigitPairingCode("1234567"))
        XCTAssertFalse(DevicePairingService.isSixDigitPairingCode("12A456"))
        XCTAssertFalse(DevicePairingService.isSixDigitPairingCode("１２３４５６"))
    }

    func testSnapshotTracksTunnelPairingAndDeveloperMode() {
        var snapshot = DevicePairingSnapshot()
        snapshot.apply(.tunnelCheckStarted)
        XCTAssertEqual(snapshot.tunnelStatus, .checking)

        snapshot.apply(.tunnelCheckCompleted(.connected(endpoint: "10.7.0.1:49152")))
        XCTAssertEqual(snapshot.tunnelStatus, .connected)
        XCTAssertEqual(snapshot.tunnelEndpoint, "10.7.0.1:49152")

        snapshot.apply(.pairingStarted)
        XCTAssertEqual(snapshot.pairingStatus, .waitingForConfirmation)
        XCTAssertEqual(snapshot.developerMode, .manualActionRequired)

        snapshot.apply(.pairingCodeReceived("004281"))
        XCTAssertEqual(snapshot.pairingStatus, .codeAvailable)
        XCTAssertEqual(snapshot.pairingCode, "004281")

        snapshot.apply(.pairingCompleted)
        XCTAssertEqual(snapshot.pairingStatus, .paired)
        XCTAssertEqual(snapshot.developerMode, .confirmedByPairing)
        XCTAssertNil(snapshot.pairingCode)
    }

    func testServiceProbesConfiguredLocalDevVPNEndpointAndPublishesResult() async {
        let recordURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("klyx-pairing-\(UUID().uuidString).plist")
        let store = PairingRecordStore(url: recordURL)
        var probed: [(String, UInt16)] = []
        let service = DevicePairingService(
            recordStore: store,
            address: { "10.7.0.1" },
            tunnelProbe: { address, port in
                probed.append((address, port))
                return .connected(endpoint: "\(address):\(port)")
            }
        )

        let result = await service.probeTunnel()

        XCTAssertTrue(result.isReachable)
        XCTAssertEqual(probed.count, 1)
        XCTAssertEqual(probed.first?.0, "10.7.0.1")
        XCTAssertEqual(probed.first?.1, 49152)
        XCTAssertEqual(service.snapshot.tunnelStatus, .connected)
    }

    func testProbeRejectsInvalidEndpointWithoutClaimingReachability() async {
        let result = await LocalDevVPNTunnelProbe.probe(address: "", port: 49152, timeout: 0.1)
        XCTAssertFalse(result.isReachable)
        XCTAssertEqual(result.endpoint, ":49152")
    }

    func testPairingRecordIsProtectedAfterCreation() throws {
        #if targetEnvironment(simulator)
        throw XCTSkip("iOS Simulator runs on the macOS host filesystem, where Data Protection attributes are not enforced.")
        #else
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("klyx-pairing-\(UUID().uuidString).plist")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("test pairing record".utf8).write(to: url)
        let store = PairingRecordStore(url: url)

        try store.protectExistingRecord()

        XCTAssertTrue(store.containsRecord)
        XCTAssertTrue(store.isProtected)
        #endif
    }

    func testMissingPairingRecordCannotBeMarkedSecure() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-pairing-\(UUID().uuidString).plist")
        let store = PairingRecordStore(url: url)
        XCTAssertThrowsError(try store.protectExistingRecord()) { error in
            XCTAssertEqual(error as? PairingRecordStoreError, .missingRecord)
        }
    }
}
