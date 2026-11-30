import Foundation
import KlyxShared
import XCTest
@testable import KlyxSign

private struct MachOSliceFixture {
    let cpuType: UInt32
    let subtype: UInt32
    let data: Data
}

final class IPAToolsTests: XCTestCase {

    func testUniversalMachOCanBeReducedToTheRequestedSlice() throws {
        let arm64 = thinHeader(cpuType: 0x0100_000c, subtype: 0)
        let intel64 = thinHeader(cpuType: 0x0100_0007, subtype: 3)
        let universal = fatBinary(slices: [
            MachOSliceFixture(cpuType: 0x0100_000c, subtype: 0, data: arm64),
            MachOSliceFixture(cpuType: 0x0100_0007, subtype: 3, data: intel64)
        ])

        let result = try MachOInspector.thin(data: universal, retaining: "arm64", path: "Payload/App")
        XCTAssertTrue(result.changed)
        XCTAssertEqual(result.removedArchitectures, ["x86_64"])
        XCTAssertEqual(result.data, arm64)
        XCTAssertEqual(MachOInspector.inspect(data: result.data).architectures, ["arm64"])
    }

    func testThinningRejectsMissingArchitectureAndMalformedSliceTables() throws {
        let arm64 = thinHeader(cpuType: 0x0100_000c, subtype: 0)
        XCTAssertThrowsError(try MachOInspector.thin(data: arm64, retaining: "x86_64", path: "App")) { error in
            guard let thinningError = error as? IPAThinningError,
                  case .architectureUnavailable = thinningError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        var malformed = fatBinary(slices: [MachOSliceFixture(cpuType: 0x0100_000c, subtype: 0, data: arm64)])
        malformed[16] = 0xff // Corrupt the 32-bit slice offset.
        XCTAssertTrue(MachOInspector.hasMachOHeaderMagic(malformed))
        XCTAssertThrowsError(try MachOInspector.thin(data: malformed, retaining: "arm64", path: "App")) { error in
            guard let thinningError = error as? IPAThinningError,
                  case .malformedUniversalBinary = thinningError else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testIPAThinningRejectsMalformedMachOInsteadOfSkippingIt() async throws {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("ipa-thinning-invalid-\(UUID().uuidString)")
        let source = work.appendingPathComponent("source", isDirectory: true)
        let app = source.appendingPathComponent("Payload/Invalid.app", isDirectory: true)
        try fileManager.createDirectory(at: app, withIntermediateDirectories: true)
        let malformed = Data([0xca, 0xfe, 0xba, 0xbe, 0x00, 0x00, 0x00, 0x00])
        try malformed.write(to: app.appendingPathComponent("Invalid"))
        let inputIPA = work.appendingPathComponent("invalid.ipa")
        try ArchiveExtractor.createZip(from: source, to: inputIPA, compressionLevel: 1)
        let reviewed = ReviewedIPA(url: inputIPA, sha256: try ArchiveSnapshot.sha256(of: inputIPA))
        defer { try? fileManager.removeItem(at: work) }

        do {
            _ = try await IPAThinningService().thin(input: reviewed, retaining: "arm64")
            XCTFail("Malformed Mach-O magic must stop thinning")
        } catch let error as IPAThinningError {
            guard case .malformedMachOBinary(let path) = error else {
                return XCTFail("Unexpected thinning error: \(error)")
            }
            XCTAssertEqual(path, "Payload/Invalid.app/Invalid")
        }
    }

    func testIPAThinningWritesNewCopyAndRemovesInvalidatedBundleSeals() async throws {
        let fileManager = FileManager.default
        let work = fileManager.temporaryDirectory.appendingPathComponent("ipa-thinning-\(UUID().uuidString)")
        let inputTree = work.appendingPathComponent("source", isDirectory: true)
        let app = inputTree.appendingPathComponent("Payload/Thin.app", isDirectory: true)
        try fileManager.createDirectory(at: app.appendingPathComponent("_CodeSignature"), withIntermediateDirectories: true)
        try Data("stale seal".utf8).write(to: app.appendingPathComponent("_CodeSignature/CodeResources"))
        try Data("stale profile".utf8).write(to: app.appendingPathComponent("embedded.mobileprovision"))
        let info: [String: Any] = [
            "CFBundleIdentifier": "org.example.thin",
            "CFBundleName": "Thin",
            "CFBundleExecutable": "Thin",
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.0"
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: app.appendingPathComponent("Info.plist"))

        let arm64 = thinHeader(cpuType: 0x0100_000c, subtype: 0)
        let intel64 = thinHeader(cpuType: 0x0100_0007, subtype: 3)
        let universal = fatBinary(slices: [
            MachOSliceFixture(cpuType: 0x0100_000c, subtype: 0, data: arm64),
            MachOSliceFixture(cpuType: 0x0100_0007, subtype: 3, data: intel64)
        ])
        try universal.write(to: app.appendingPathComponent("Thin"))

        let inputIPA = work.appendingPathComponent("input.ipa")
        try ArchiveExtractor.createZip(from: inputTree, to: inputIPA, compressionLevel: 1)
        let inputHash = try ArchiveSnapshot.sha256(of: inputIPA)
        let reviewed = ReviewedIPA(url: inputIPA, sha256: inputHash)
        defer {
            try? fileManager.removeItem(at: work)
        }

        let report = try await IPAThinningService().thin(input: reviewed, retaining: "arm64")
        defer { try? fileManager.removeItem(at: report.outputURL) }
        XCTAssertEqual(report.changedBinaryCount, 1)
        XCTAssertEqual(report.removedArchitectures, ["x86_64"])
        XCTAssertTrue(fileManager.fileExists(atPath: report.outputURL.path))
        XCTAssertEqual(try ArchiveSnapshot.sha256(of: inputIPA), inputHash)

        let outputTree = work.appendingPathComponent("output", isDirectory: true)
        _ = try ArchiveSnapshot.extract(report.outputURL, into: outputTree)
        let outputApp = outputTree.appendingPathComponent("Payload/Thin.app", isDirectory: true)
        let outputExecutable = try Data(contentsOf: outputApp.appendingPathComponent("Thin"))
        XCTAssertEqual(MachOInspector.inspect(data: outputExecutable).architectures, ["arm64"])
        XCTAssertFalse(fileManager.fileExists(atPath: outputApp.appendingPathComponent("_CodeSignature").path))
        XCTAssertFalse(fileManager.fileExists(atPath: outputApp.appendingPathComponent("embedded.mobileprovision").path))
    }

    private func thinHeader(cpuType: UInt32, subtype: UInt32) -> Data {
        var bytes = Data()
        appendLE32(0xfeed_facf, to: &bytes)
        appendLE32(cpuType, to: &bytes)
        appendLE32(subtype, to: &bytes)
        appendLE32(2, to: &bytes) // MH_EXECUTE
        appendLE32(0, to: &bytes) // ncmds
        appendLE32(0, to: &bytes) // sizeofcmds
        appendLE32(0, to: &bytes) // flags
        appendLE32(0, to: &bytes) // reserved
        return bytes
    }

    private func fatBinary(slices: [MachOSliceFixture]) -> Data {
        let tableEnd = 8 + slices.count * 20
        var offset = tableEnd
        var entries = Data()
        var payload = Data()
        for slice in slices {
            appendBE32(slice.cpuType, to: &entries)
            appendBE32(slice.subtype, to: &entries)
            appendBE32(UInt32(offset), to: &entries)
            appendBE32(UInt32(slice.data.count), to: &entries)
            appendBE32(0, to: &entries) // alignment exponent
            payload.append(slice.data)
            offset += slice.data.count
        }
        var result = Data([0xca, 0xfe, 0xba, 0xbe])
        appendBE32(UInt32(slices.count), to: &result)
        result.append(entries)
        result.append(payload)
        return result
    }

    private func appendLE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 24))
    }

    private func appendBE32(_ value: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value >> 24))
        data.append(UInt8(truncatingIfNeeded: value >> 16))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
        data.append(UInt8(truncatingIfNeeded: value))
    }
}
