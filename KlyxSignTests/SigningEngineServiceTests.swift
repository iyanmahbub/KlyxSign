import XCTest
@testable import KlyxSign

@MainActor
final class SigningEngineServiceTests: XCTestCase {
    @MainActor
    private final class TestEngine: SigningEngineClient {
        var certificateStatus = 0
        var checkedCertificate: Data?
        var appSignCalls = 0
        var archiveSignCalls = 0
        var archiveSignSucceeds = true
        var writesArchiveOutput = true
        var lastArchiveOutputPath: String?
        var lastWorkDirectory: String?

        func checkCertificate(_ certificate: Data?, password: String) -> Int {
            checkedCertificate = certificate
            return certificateStatus
        }

        func signApp(at path: String,
                     bundleID: String,
                     certificate: Data?,
                     password: String,
                     completion: @escaping (Bool, NSError?) -> Void) -> Progress {
            appSignCalls += 1
            completion(false, NSError(domain: "SigningEngineServiceTests", code: 1))
            return Progress(totalUnitCount: 100)
        }

        func signIPA(at path: String,
                     outputPath: String,
                     workDirectory: String,
                     bundleID: String?,
                     certificate: Data?,
                     password: String,
                     completion: @escaping (Bool, NSError?) -> Void) -> Progress {
            archiveSignCalls += 1
            lastArchiveOutputPath = outputPath
            lastWorkDirectory = workDirectory
            if writesArchiveOutput {
                let bytes = Data((archiveSignSucceeds ? "signed" : "partial").utf8)
                try? bytes.write(to: URL(fileURLWithPath: outputPath))
            }
            completion(archiveSignSucceeds,
                       archiveSignSucceeds ? nil : NSError(domain: "SigningEngineServiceTests", code: 2))
            return Progress(totalUnitCount: 100)
        }
    }

    func testReadinessUsesInjectedMaterialAndEngineStatus() {
        let engine = TestEngine()
        let certificate = Data([0x01, 0x02, 0x03])
        let service = SigningEngineService(engine: engine, materialProvider: {
            SigningEngineService.CertificateMaterial(p12: certificate, password: "test-password")
        })

        XCTAssertTrue(service.isReady)
        XCTAssertEqual(engine.checkedCertificate, certificate)
        XCTAssertEqual(service.readinessNote, "Certificate unlocked.")
    }

    func testMissingCertificatePublishesFailureWithoutCallingSigner() async {
        let engine = TestEngine()
        let service = SigningEngineService(engine: engine, materialProvider: { nil })

        do {
            _ = try await service.sign(ipa: URL(fileURLWithPath: "/not-used/test.ipa"))
            XCTFail("Signing without certificate material must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("No certificate"))
        }

        guard case let .failed(reason) = service.state else {
            return XCTFail("Expected a failed signing state, got \(service.state)")
        }
        XCTAssertTrue(reason.contains("No certificate"))
        XCTAssertEqual(engine.appSignCalls, 0)
        XCTAssertEqual(engine.archiveSignCalls, 0)
    }

    func testEngineUnlockFailureIsNotReportedReady() {
        let engine = TestEngine()
        engine.certificateStatus = -7
        let service = SigningEngineService(engine: engine, materialProvider: {
            SigningEngineService.CertificateMaterial(p12: Data([0x01]), password: "wrong")
        })

        XCTAssertFalse(service.isReady)
        XCTAssertTrue(service.readinessNote.contains("engine returned -7"))
    }

    func testFailedArchiveSignRemovesPartialOutputAndPreservesInput() async throws {
        let paths = try makeTestDirectories()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let archive = paths.root.appendingPathComponent("source.ipa")
        let original = Data("original archive".utf8)
        try original.write(to: archive)

        let engine = TestEngine()
        engine.archiveSignSucceeds = false
        let service = SigningEngineService(engine: engine,
                                           materialProvider: testMaterial,
                                           directories: SigningEngineDirectories(work: paths.work,
                                                                                 signed: paths.signed))

        do {
            _ = try await service.sign(ipa: archive)
            XCTFail("The injected engine reports failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Signing failed"))
        }

        let output = URL(fileURLWithPath: try XCTUnwrap(engine.lastArchiveOutputPath))
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path),
                       "A partial artifact must not be left in the Signed directory")
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.work.path), [])
        guard case .failed = service.state else {
            return XCTFail("The observable signing state should be failed")
        }
    }

    func testSuccessfulArchiveSignNeverOverwritesExistingSignedArtifact() async throws {
        let paths = try makeTestDirectories()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        let archive = paths.root.appendingPathComponent("source.ipa")
        let original = Data("original archive".utf8)
        try original.write(to: archive)
        let existing = paths.signed.appendingPathComponent("source.ipa")
        let previousSigned = Data("previous successful artifact".utf8)
        try previousSigned.write(to: existing)

        let engine = TestEngine()
        let service = SigningEngineService(engine: engine,
                                           materialProvider: testMaterial,
                                           directories: SigningEngineDirectories(work: paths.work,
                                                                                 signed: paths.signed))
        let result = try await service.sign(ipa: archive)

        XCTAssertNotEqual(result.standardizedFileURL, existing.standardizedFileURL)
        XCTAssertEqual(try Data(contentsOf: existing), previousSigned)
        XCTAssertEqual(try Data(contentsOf: result), Data("signed".utf8))
        XCTAssertEqual(try Data(contentsOf: archive), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: paths.work.path), [])
        guard case .finished(let output) = service.state else {
            return XCTFail("The observable signing state should be finished")
        }
        XCTAssertEqual(output, result)
    }

    private var testMaterial: () -> SigningEngineService.CertificateMaterial? {
        { SigningEngineService.CertificateMaterial(p12: Data([0x01]), password: "test") }
    }

    private func makeTestDirectories() throws -> (root: URL, work: URL, signed: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("klyx-signing-tests-\(UUID().uuidString)", isDirectory: true)
        let work = root.appendingPathComponent("Work", isDirectory: true)
        let signed = root.appendingPathComponent("Signed", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: signed, withIntermediateDirectories: true)
        return (root, work, signed)
    }
}
