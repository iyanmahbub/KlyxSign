import XCTest
@testable import KlyxSign

@MainActor
final class DeviceInstallServiceTests: XCTestCase {
    private final class Backend: PairingBackend {
        var isLinked = true
        var hasPairingRecord = true
        var reachable = true
        var events: [String] = []

        func check(address: String) async throws -> String {
            events.append("check " + address)
            guard reachable else { throw URLError(.cannotConnectToHost) }
            return "connected"
        }

        func install(_ ipa: URL, address: String, progress: @escaping (Int, String) -> Void) async throws {
            events.append("install " + ipa.lastPathComponent + " " + address)
            progress(100, "done")
        }
    }

    func testBuildCapabilityMatchesSimulatorABI() {
        let service = DeviceInstallService { "unused" }
        #if targetEnvironment(simulator)
        XCTAssertFalse(service.isTunnelAvailable)
        #else
        XCTAssertTrue(service.isTunnelAvailable)
        #endif
    }

    func testMissingPrerequisitesNeverOpenTransport() async {
        let backend = Backend()
        let service = DeviceInstallService(backend: backend) { "device" }
        for (linked, paired) in [(false, true), (true, false)] {
            backend.isLinked = linked
            backend.hasPairingRecord = paired
            do {
                try await service.install(signedIPA: URL(fileURLWithPath: "/unused.ipa")) { _, _ in }
                XCTFail("Missing prerequisite")
            } catch {
                XCTAssertEqual(error as? DeviceInstallError, linked ? .notPaired : .unavailable)
            }
        }
        XCTAssertTrue(backend.events.isEmpty)
    }

    func testFailedHandshakePreventsUploadAndAllowsRetry() async throws {
        let backend = Backend()
        var addresses = ["first", "second"]
        let service = DeviceInstallService(backend: backend) { addresses.removeFirst() }
        let ipa = URL(fileURLWithPath: "/signed.ipa")
        backend.reachable = false
        do {
            try await service.install(signedIPA: ipa) { _, _ in }
            XCTFail("An unreachable device cannot receive the IPA")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
        XCTAssertEqual(backend.events, ["check first"])
        backend.reachable = true
        var progress: [Int] = []
        try await service.install(signedIPA: ipa) { percent, _ in progress.append(percent) }
        XCTAssertEqual(backend.events, ["check first", "check second", "install signed.ipa second"])
        XCTAssertEqual(progress, [0, 100])
    }
}
