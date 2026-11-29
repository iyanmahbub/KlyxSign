import XCTest
@testable import KlyxSign

@MainActor
final class DeviceInstallServiceTests: XCTestCase {
    private final class Backend: PairingBackend {
        var isLinked = true
        var hasPairingRecord = true
        var reachable = true
        var installFails = false
        var events: [String] = []

        func check(address: String) async throws -> String {
            events.append("check " + address)
            guard reachable else { throw URLError(.cannotConnectToHost) }
            return "connected"
        }

        func install(_ ipa: URL, address: String, progress: @escaping (Int, String) -> Void) async throws {
            events.append("install " + ipa.lastPathComponent + " " + address)
            if installFails { throw URLError(.networkConnectionLost) }
            progress(100, "done")
        }
    }

    func testProgressStagesAreSuitableForLiveActivities() {
        XCTAssertEqual(DeviceInstallService.activityStage("upload"), "Transferring")
        XCTAssertEqual(DeviceInstallService.activityStage("install"), "Installing")
        XCTAssertEqual(DeviceInstallService.activityStage("done"), "Installed (transport-reported)")
        XCTAssertEqual(DeviceInstallService.activityStage("tunnel"), "Checking LocalDevVPN")
    }

    func testBuildCapabilityMatchesSimulatorABI() {
        let service = DeviceInstallService(address: { "unused" })
        #if targetEnvironment(simulator)
        XCTAssertFalse(service.isTunnelAvailable)
        #else
        XCTAssertTrue(service.isTunnelAvailable)
        #endif
    }

    func testMissingPrerequisitesNeverOpenTransport() async {
        let backend = Backend()
        let service = DeviceInstallService(backend: backend, address: { "device" })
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

    func testUnreachableLocalDevVPNTunnelPreventsHandshakeAndUpload() async {
        let backend = Backend()
        let service = DeviceInstallService(
            backend: backend,
            address: { "10.7.0.1" },
            tunnelProbe: { address in
                .unreachable(endpoint: "\(address):49152", reason: "connection timed out")
            }
        )

        do {
            try await service.install(signedIPA: URL(fileURLWithPath: "/signed.ipa")) { _, _ in }
            XCTFail("An unreachable LocalDevVPN tunnel must fail before pairing")
        } catch let error as DeviceInstallError {
            guard case .preflightFailure(let detail) = error else {
                return XCTFail("Expected a known tunnel preflight failure")
            }
            XCTAssertTrue(detail.contains("10.7.0.1:49152"))
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertTrue(backend.events.isEmpty)
    }

    func testFailedHandshakePreventsUploadAndAllowsRetry() async throws {
        let backend = Backend()
        var addresses = ["first", "second"]
        let service = DeviceInstallService(
            backend: backend,
            address: { addresses.removeFirst() },
            tunnelProbe: { address in .connected(endpoint: "\(address):49152") }
        )
        let ipa = URL(fileURLWithPath: "/signed.ipa")
        backend.reachable = false
        do {
            try await service.install(signedIPA: ipa) { _, _ in }
            XCTFail("An unreachable device cannot receive the IPA")
        } catch let error as DeviceInstallError {
            guard case .preflightFailure = error else { return XCTFail("Expected a known preflight failure") }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(backend.events, ["check first"])
        backend.reachable = true
        var progress: [Int] = []
        try await service.install(signedIPA: ipa) { percent, _ in progress.append(percent) }
        XCTAssertEqual(backend.events, ["check first", "check second", "install signed.ipa second"])
        XCTAssertEqual(progress, [0, 0, 100])
    }

    func testInstallFailureAfterDispatchIsReportedAsUnknownOutcome() async {
        let backend = Backend()
        backend.installFails = true
        let service = DeviceInstallService(
            backend: backend,
            address: { "device" },
            tunnelProbe: { address in .connected(endpoint: "\(address):49152") }
        )

        do {
            try await service.install(signedIPA: URL(fileURLWithPath: "/signed.ipa")) { _, _ in }
            XCTFail("Expected the simulated connection loss")
        } catch let error as DeviceInstallError {
            guard case .outcomeUnknown = error else { return XCTFail("Expected an unknown delivery outcome") }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(backend.events, ["check device", "install signed.ipa device"])
    }
}
