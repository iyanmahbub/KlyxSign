//
//  VaultFormatTests.swift
//  KlyxSignTests
//
//  The .klyxbackup format: round trip, and the four ways an archive should fail closed.
//
//  `EncryptedVaultService` takes its data sources as closures, so these run without
//  AppState, without the engines, and without writing anything except one temp file.
//  `restore(archiveData:password:)` exists precisely so the reader can be tested on
//  bytes rather than on a URL.
//
//  These are the tests that would have caught the header-length bug: the reader had
//  `cursor == 42` while the writer emitted 46, so every archive this build produced
//  would have been rejected as truncated. Assert on `headerSize` and on a real
//  round trip, never on the doc comment.
//

import XCTest
@testable import KlyxSign

@MainActor
final class VaultFormatTests: XCTestCase {

    private func makeService(sources: [EncryptedVaultService.Payload.SourceRecord] = [
        .init(name: "Example", url: "https://example.com/repo.json")
    ]) -> EncryptedVaultService {
        var stored = sources
        return EncryptedVaultService(
            loadSources: { stored },
            loadTweaks: { ["frida.dylib"] },
            loadCertificates: {
                [.init(nickname: "Personal",
                       teamID: nil,
                       expiresAt: Date(timeIntervalSince1970: 1_800_000_000),
                       fromAppleID: true,
                       added: Date(timeIntervalSince1970: 1_700_000_000))]
            },
            applySources: { stored = $0 },
            applyTweaks: { _ in }
        )
    }

    private let password = "correct horse battery staple"

    func testHeaderLengthMatchesTheDocumentedLayout() {
        // 8 magic + 1 version + 1 kdf + 4 rounds + 16 salt + 12 nonce + 4 length
        XCTAssertEqual(EncryptedVaultService.headerSize, 46)
    }

    func testRoundTripRestoresTheSameContent() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        let data = try Data(contentsOf: url)
        XCTAssertGreaterThan(data.count, EncryptedVaultService.headerSize)

        let report = try await service.restore(archiveData: data, password: password)
        XCTAssertEqual(report.sources, 1)
        XCTAssertEqual(report.tweaks, 1)
        XCTAssertEqual(report.certificates, 1)
        // The archive cannot carry binaries, so it must say so rather than claim success.
        XCTAssertFalse(report.skipped.isEmpty)
    }

    func testUnboundedKDFAndTrailingBytesFailBeforeApplyingPayload() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Data(contentsOf: url)
        var expensive = archive
        expensive.replaceSubrange(10..<14, with: [0xff, 0xff, 0xff, 0xff])
        for invalid in [expensive, archive + Data([0])] {
            do {
                _ = try await service.restore(archiveData: invalid, password: password)
                XCTFail("Invalid envelope accepted")
            } catch {
                XCTAssertNil(service.lastRestore)
            }
        }
    }

    func testWrongPasswordFailsClosed() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        let data = try Data(contentsOf: url)

        do {
            _ = try await service.restore(archiveData: data, password: "nope")
            XCTFail("expected wrongPasswordOrCorrupt")
        } catch {
            guard case EncryptedVaultService.VaultError.wrongPasswordOrCorrupt = error else {
                return XCTFail("expected wrongPasswordOrCorrupt, got \(error)")
            }
        }
    }

    func testTamperedCiphertextFailsClosed() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        var data = try Data(contentsOf: url)
        data[data.count - 1] ^= 0x01
        do {
            _ = try await service.restore(archiveData: data, password: password)
            XCTFail("expected a throw")
        } catch {}
    }

    func testTamperedHeaderFailsClosed() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        var data = try Data(contentsOf: url)
        // The round count lives at offset 10. Changing it must not be accepted: the
        // header is authenticated as additional data, and it also feeds the key.
        data[10] = 0x01
        data[11] = 0x00
        do {
            _ = try await service.restore(archiveData: data, password: password)
            XCTFail("expected a throw")
        } catch {}
    }

    func testTruncatedArchiveFailsClosed() async throws {
        let service = makeService()
        let url = try await service.export(password: password)
        let data = try Data(contentsOf: url)
        let cut = data.prefix(data.count - 5)
        do {
            _ = try await service.restore(archiveData: cut, password: password)
            XCTFail("expected a throw")
        } catch {}
    }

    func testEmptyPasswordIsRejectedBeforeEncrypting() async throws {
        let service = makeService()
        do {
            _ = try await service.export(password: "")
            XCTFail("an empty password must not produce an archive")
        } catch {
            guard case EncryptedVaultService.VaultError.emptyPassword = error else {
                return XCTFail("expected emptyPassword, got \(error)")
            }
        }
    }

    func testEmptyVaultRefusesToExport() async throws {
        var stored: [EncryptedVaultService.Payload.SourceRecord] = []
        let empty = EncryptedVaultService(loadSources: { stored },
                                          loadTweaks: { [] },
                                          loadCertificates: { [] },
                                          applySources: { stored = $0 },
                                          applyTweaks: { _ in })
        do {
            _ = try await empty.export(password: password)
            XCTFail("nothing to export should not produce an archive")
        } catch {
            guard case EncryptedVaultService.VaultError.nothingToExport = error else {
                return XCTFail("expected nothingToExport, got \(error)")
            }
        }
    }
}
