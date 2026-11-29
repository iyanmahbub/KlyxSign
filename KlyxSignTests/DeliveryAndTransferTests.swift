//
//  DeliveryAndTransferTests.swift
//  KlyxSignTests
//
//  Unit tests for dual-path delivery (pairing tunnel with loopback OTA fallback),
//  RFC 7233 Range streaming, manifest generation, and the token-protected
//  multi-file LAN/WebDAV transfer server.

import KlyxShared
import XCTest
@testable import KlyxSign

@MainActor
final class DeliveryAndTransferTests: XCTestCase {

    // MARK: - Fakes

    private final class FakeTunnel: DeviceInstallPort {
        var isTunnelAvailable: Bool
        var isPaired: Bool
        var installError: DeviceInstallError?
        var installCalls = 0

        init(available: Bool, paired: Bool, error: DeviceInstallError? = nil) {
            isTunnelAvailable = available
            isPaired = paired
            installError = error
        }

        func install(signedIPA: URL, progress: @escaping (Int, String) -> Void) async throws {
            installCalls += 1
            if let installError { throw installError }
            guard isTunnelAvailable else { throw DeviceInstallError.unavailable }
            guard isPaired else { throw DeviceInstallError.notPaired }
            progress(100, "done")
        }
    }

    private final class FakeOTA: OTAInstaller {
        var isRunning = false
        var manifestURL: URL? = URL(string: "http://127.0.0.1:1234/manifest.plist?t=x")
        var installURL: URL? = URL(string: "itms-services://?action=download-manifest&url=x")
        var onChange: (() -> Void)?
        var serveCalls = 0
        var startError: Error?

        func serve(ipa: URL, bundleID: String, version: String, title: String, icon: Data?) {
            serveCalls += 1
        }

        func start() async throws {
            if let startError { throw startError }
            isRunning = true
        }

        func stop() {
            isRunning = false
        }
    }

    private func makeCoordinator(tunnel: FakeTunnel?, ota: FakeOTA, mode: InstallTransportMode) throws -> AppDeliveryCoordinator {
        let journalURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".json")
        let suiteDefaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        return AppDeliveryCoordinator(
            device: tunnel,
            ota: ota,
            initialMode: mode,
            defaults: suiteDefaults,
            journal: DeliveryAttemptJournal(fileURL: journalURL),
            opener: { _ in true }
        )
    }

    private func makeIPA() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".ipa")
        try Data([0x50, 0x4B, 0x03, 0x04, 0x00]).write(to: url)
        return url
    }

    // MARK: - Dual-path delivery

    func testAutomaticFallsBackToOTAWhenTunnelUnavailable() async throws {
        let tunnel = FakeTunnel(available: false, paired: false)
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .automatic)

        let outcome = try await coordinator.deliver(
            signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
            displayName: "Example", requireTunnel: false
        ) { _ in }

        XCTAssertEqual(outcome.channel, .overTheAir)
        XCTAssertTrue(outcome.fellBackFromTunnel)
        XCTAssertEqual(tunnel.installCalls, 0)
        XCTAssertEqual(ota.serveCalls, 1)
    }

    func testAutomaticUsesTunnelWhenReady() async throws {
        let tunnel = FakeTunnel(available: true, paired: true)
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .automatic)

        let outcome = try await coordinator.deliver(
            signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
            displayName: "Example", requireTunnel: false
        ) { _ in }

        XCTAssertEqual(outcome.channel, .pairedDevice)
        XCTAssertFalse(outcome.fellBackFromTunnel)
        XCTAssertEqual(tunnel.installCalls, 1)
        XCTAssertEqual(ota.serveCalls, 0)
    }

    func testAutomaticFallsBackWhenTunnelPreflightFails() async throws {
        let tunnel = FakeTunnel(available: true, paired: true,
                                error: .preflightFailure("handshake failed"))
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .automatic)

        let outcome = try await coordinator.deliver(
            signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
            displayName: "Example", requireTunnel: false
        ) { _ in }

        XCTAssertEqual(outcome.channel, .overTheAir)
        XCTAssertTrue(outcome.fellBackFromTunnel)
        XCTAssertEqual(tunnel.installCalls, 1)
        XCTAssertEqual(ota.serveCalls, 1)
    }

    func testAutomaticDoesNotFallBackOnUnknownOutcome() async throws {
        let tunnel = FakeTunnel(available: true, paired: true,
                                error: .outcomeUnknown("connection lost"))
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .automatic)

        do {
            _ = try await coordinator.deliver(
                signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
                displayName: "Example", requireTunnel: false
            ) { _ in }
            XCTFail("An ambiguous tunnel outcome must not fall back")
        } catch let error as DeviceInstallError {
            guard case .outcomeUnknown = error else {
                return XCTFail("Expected outcomeUnknown, got \(error)")
            }
        }
        XCTAssertEqual(ota.serveCalls, 0)
    }

    func testPairingTunnelOnlyThrowsWhenUnavailable() async throws {
        let tunnel = FakeTunnel(available: false, paired: false)
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .pairingTunnel)

        do {
            _ = try await coordinator.deliver(
                signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
                displayName: "Example", requireTunnel: false
            ) { _ in }
            XCTFail("Tunnel-only mode must fail when the tunnel is unavailable")
        } catch let error as DeviceInstallError {
            XCTAssertEqual(error, .unavailable)
        }
        XCTAssertEqual(ota.serveCalls, 0)
    }

    func testLoopbackOTAOnlyUsesOTA() async throws {
        let tunnel = FakeTunnel(available: true, paired: true)
        let ota = FakeOTA()
        let coordinator = try makeCoordinator(tunnel: tunnel, ota: ota, mode: .loopbackOTA)

        let outcome = try await coordinator.deliver(
            signedIPA: makeIPA(), bundleID: "com.example.app", version: "1.0",
            displayName: "Example", requireTunnel: false
        ) { _ in }

        XCTAssertEqual(outcome.channel, .overTheAir)
        XCTAssertFalse(outcome.fellBackFromTunnel)
        XCTAssertEqual(tunnel.installCalls, 0)
        XCTAssertEqual(ota.serveCalls, 1)
    }

    func testTransportModeTitles() {
        XCTAssertEqual(InstallTransportMode.automatic.title, "Auto (Tunnel → OTA)")
        XCTAssertEqual(InstallTransportMode.pairingTunnel.title, "Pairing Tunnel Only")
        XCTAssertEqual(InstallTransportMode.loopbackOTA.title, "Local OTA Only")
    }

    // MARK: - RFC 7233 Range parsing

    func testRangeClosedForm() {
        guard case .satisfiable(let range) = HTTPByteRange.parse("bytes=0-1023", totalLength: 2048) else {
            return XCTFail("bytes=0-1023 must be satisfiable")
        }
        XCTAssertEqual(range.start, 0)
        XCTAssertEqual(range.end, 1023)
        XCTAssertEqual(range.length, 1024)
    }

    func testRangeOpenEndedForm() {
        guard case .satisfiable(let range) = HTTPByteRange.parse("bytes=1024-", totalLength: 2048) else {
            return XCTFail("bytes=1024- must be satisfiable")
        }
        XCTAssertEqual(range.start, 1024)
        XCTAssertEqual(range.end, 2047)
    }

    func testRangeEndIsClampedToRepresentation() {
        guard case .satisfiable(let range) = HTTPByteRange.parse("bytes=0-99999", totalLength: 2048) else {
            return XCTFail("An over-long end must clamp, not fail")
        }
        XCTAssertEqual(range.end, 2047)
    }

    func testRangeOutOfBoundsIsUnsatisfiable() {
        guard case .unsatisfiable = HTTPByteRange.parse("bytes=9999-", totalLength: 2048) else {
            return XCTFail("A start beyond the end must be unsatisfiable (416)")
        }
        guard case .unsatisfiable = HTTPByteRange.parse("bytes=2048-", totalLength: 2048) else {
            return XCTFail("A start exactly at the end must be unsatisfiable (416)")
        }
    }

    func testRangeInvalidIsIgnored() {
        for header in ["items=0-1", "bytes=abc", "bytes=5-2", "bytes=0-1,5-6", ""] {
            guard case .invalid = HTTPByteRange.parse(header, totalLength: 2048) else {
                return XCTFail("\(header) must be invalid (serve full 200)")
            }
        }
        guard case .full = HTTPByteRange.parse(nil, totalLength: 2048) else {
            return XCTFail("A missing Range header must serve the full body")
        }
    }

    // MARK: - Manifest generation

    func testManifestPlistCarriesPackageAndMetadata() throws {
        let ipaURL = URL(string: "http://127.0.0.1:1234/app.ipa?t=abc")!
        let iconURL = URL(string: "http://127.0.0.1:1234/icon.png?t=abc")!
        let data = LoopbackOTAServer.manifestPlist(
            bundleID: "com.example.app", version: "2.1", title: "Example",
            ipaURL: ipaURL, iconURL: iconURL
        )
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        let items = plist?["items"] as? [[String: Any]]
        let item = try XCTUnwrap(items?.first)
        let assets = item["assets"] as? [[String: String]]
        XCTAssertTrue(assets?.contains(where: { $0["kind"] == "software-package" && $0["url"] == ipaURL.absoluteString }) == true)
        let metadata = item["metadata"] as? [String: String]
        XCTAssertEqual(metadata?["bundle-identifier"], "com.example.app")
        XCTAssertEqual(metadata?["bundle-version"], "2.1")
        XCTAssertEqual(metadata?["kind"], "software")
        XCTAssertEqual(metadata?["title"], "Example")
    }

    func testItmsInstallURLWrapsManifest() throws {
        let manifest = URL(string: "http://127.0.0.1:1234/manifest.plist?t=abc")!
        let install = try XCTUnwrap(LoopbackOTAServer.itmsInstallURL(manifestURL: manifest))
        XCTAssertTrue(install.absoluteString.hasPrefix("itms-services://?action=download-manifest&url="))
        XCTAssertTrue(install.absoluteString.contains("manifest.plist"))
    }

    // MARK: - LAN authorisation

    func testLANRejectsRequestsWithoutPINOrToken() {
        XCTAssertFalse(LocalTransferService.isAuthorized(headers: [:], pin: "123456", token: "abc"))
        XCTAssertFalse(LocalTransferService.isAuthorized(headers: ["authorization": "Bearer wrong"], pin: "123456", token: "abc"))
        XCTAssertFalse(LocalTransferService.isAuthorized(headers: ["x-klyx-pin": "000000"], pin: "123456", token: "abc"))
    }

    func testLANAcceptsPINAndToken() {
        XCTAssertTrue(LocalTransferService.isAuthorized(headers: ["authorization": "Bearer 123456"], pin: "123456", token: "abc"))
        XCTAssertTrue(LocalTransferService.isAuthorized(headers: ["authorization": "Bearer abc"], pin: "123456", token: "abc"))
        XCTAssertTrue(LocalTransferService.isAuthorized(headers: ["x-klyx-pin": "123456"], pin: "123456", token: "abc"))
        let basic = Data("user:123456".utf8).base64EncodedString()
        XCTAssertTrue(LocalTransferService.isAuthorized(headers: ["authorization": "Basic \(basic)"], pin: "123456", token: "abc"))
    }

    func testSessionPINIsSixDigits() throws {
        let pin = try LocalTransferService.makePIN()
        XCTAssertEqual(pin.count, 6)
        XCTAssertTrue(pin.allSatisfy { $0.isNumber })
    }

    // MARK: - File classification & hashing

    func testAcceptsFileCoversAllLANKinds() {
        XCTAssertTrue(LocalTransferService.acceptsFile(named: "app.ipa", data: Data([0x50, 0x4B, 3, 4])))
        XCTAssertTrue(LocalTransferService.acceptsFile(named: "tweak.deb", data: Data("!<arch>\n".utf8)))
        XCTAssertTrue(LocalTransferService.acceptsFile(named: "lib.dylib", data: Data([0xCF, 0xFA, 0xED, 0xFE])))
        XCTAssertTrue(LocalTransferService.acceptsFile(named: "cert.p12", data: Data([0x30, 0x82])))
        XCTAssertTrue(LocalTransferService.acceptsFile(named: "profile.mobileprovision", data: Data("<?xml".utf8)))
        XCTAssertFalse(LocalTransferService.acceptsFile(named: "notes.txt", data: Data("hello".utf8)))
        XCTAssertFalse(LocalTransferService.acceptsFile(named: "app.ipa", data: Data([0, 1])))
    }

    func testSHA256MatchesKnownVector() {
        XCTAssertEqual(
            LocalTransferService.sha256Hex(of: Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    // MARK: - WebDAV routing

    func testWebDAVPathAndMethodRouting() {
        XCTAssertTrue(LocalTransferService.isWebDAVPath("/dav/"))
        XCTAssertTrue(LocalTransferService.isWebDAVPath("/dav/app.ipa"))
        XCTAssertFalse(LocalTransferService.isWebDAVPath("/upload/x"))
        XCTAssertFalse(LocalTransferService.isWebDAVPath("/"))
        XCTAssertTrue(LocalTransferService.webDAVMethodAllowed("PROPFIND"))
        XCTAssertTrue(LocalTransferService.webDAVMethodAllowed("PUT"))
        XCTAssertTrue(LocalTransferService.webDAVMethodAllowed("DELETE"))
        XCTAssertFalse(LocalTransferService.webDAVMethodAllowed("PATCH"))
        XCTAssertEqual(LocalTransferService.davFileName(from: "/dav/My%20App.ipa"), "My App.ipa")
        XCTAssertNil(LocalTransferService.davFileName(from: "/dav/"))
        XCTAssertNil(LocalTransferService.davFileName(from: "/upload/app.ipa"))
    }

    func testPropfindXMLListsEntries() {
        let xml = LocalTransferService.propfindXML(
            entries: [
                LocalTransferService.WebDAVEntry(
                    name: "app.ipa",
                    isCollection: false,
                    size: 42,
                    modified: Date(timeIntervalSince1970: 0)
                )
            ],
            href: "/dav/"
        )
        XCTAssertTrue(xml.contains("multistatus"))
        XCTAssertTrue(xml.contains("app.ipa"))
        XCTAssertTrue(xml.contains("<getcontentlength>42</getcontentlength>"))
        XCTAssertTrue(xml.contains("<collection/>"))
    }

    // MARK: - HTTP methods & multi-file parts

    func testParserAcceptsWebDAVMethods() {
        for method in ["OPTIONS", "PROPFIND", "PUT", "DELETE", "HEAD"] {
            let raw = Data("\(method) /dav/app.ipa HTTP/1.1\r\nHost: klyxsign.local\r\nContent-Length: 0\r\n\r\n".utf8)
            XCTAssertEqual(HTTPRequest.parse(raw)?.method, method)
        }
    }

    func testMultipartPartsExtractEveryFile() {
        let boundary = "KlyxTestBoundary42"
        var body = Data()
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"a.ipa\"\r\n\r\n".utf8))
        body.append(Data([0x50, 0x4B, 3, 4]))
        body.append(Data("\r\n--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"b.deb\"\r\n\r\n".utf8))
        body.append(Data("!<arch>\n".utf8))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var head = Data("POST /upload HTTP/1.1\r\nHost: klyxsign.local\r\n".utf8)
        head.append(Data("Content-Type: multipart/form-data; boundary=\(boundary)\r\n".utf8))
        head.append(Data("Content-Length: \(body.count)\r\n\r\n".utf8))
        head.append(body)
        let request = HTTPRequest.parse(head)
        let parts = request?.multipartParts ?? []
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts.first?.filename, "a.ipa")
        XCTAssertEqual(parts.last?.filename, "b.deb")
        XCTAssertEqual(parts.last?.data, Data("!<arch>\n".utf8))
    }

    // MARK: - QR code

    func testQRMatrixHasFunctionPatterns() throws {
        let matrix = try XCTUnwrap(QRCodeGenerator.matrix(for: "http://klyxsign.local:8080"))
        XCTAssertEqual(matrix.size, 25)
        XCTAssertEqual(matrix.modules.count, matrix.size)
        // Finder pattern corners are dark.
        XCTAssertTrue(matrix.modules[0][0])
        XCTAssertTrue(matrix.modules[0][6])
        XCTAssertTrue(matrix.modules[6][0])
        // Dark module.
        XCTAssertTrue(matrix.modules[matrix.size - 8][8])
    }

    func testQRMatrixRejectsOversizedPayloads() {
        XCTAssertNil(QRCodeGenerator.matrix(for: String(repeating: "a", count: 100)))
    }
}
