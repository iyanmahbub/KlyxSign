//
//  CodeDirectorySerializer.swift
//  KlyxSign/Services/Signing
//
//  Serializes `CS_CodeDirectory` v20400 (with SHA-256 special slots -7..-1 and
//  4096-byte page digests) and `CS_SuperBlob` (`0xFADE0CC0`).
//

import CryptoKit
import Foundation

extension CodeSignerService {

    static let codeSignPageSizeBytes = 4096
    static let codeSignPageSizeShift: UInt8 = 12

    // swiftlint:disable:next function_parameter_count
    static func buildCodeDirectory(
        machOBytes: Data,
        codeLimit: Int,
        identifier: String,
        teamID: String,
        execSegBase: UInt64,
        execSegLimit: UInt64,
        isMainExecutable: Bool,
        infoPlistData: Data?,
        requirementsBlob: Data,
        codeResourcesData: Data?,
        xmlEntitlementsBlob: Data?,
        derEntitlementsBlob: Data?
    ) -> Data {
        let zeroHash = Data(count: 32)
        let xmlEnt = xmlEntitlementsBlob.flatMap { $0.isEmpty ? nil : $0 }
        let derEnt = derEntitlementsBlob.flatMap { $0.isEmpty ? nil : $0 }
        let specialSlots: [Data] // Ordered from -nSpecialSlots up to -1
        if xmlEnt != nil || derEnt != nil {
            specialSlots = [
                derEnt.map { Data(SHA256.hash(data: $0)) } ?? zeroHash,             // -7
                zeroHash,                                                             // -6
                xmlEnt.map { Data(SHA256.hash(data: $0)) } ?? zeroHash,             // -5
                zeroHash,                                                             // -4
                codeResourcesData.flatMap { $0.isEmpty ? nil : $0 }
                    .map { Data(SHA256.hash(data: $0)) } ?? zeroHash,               // -3
                Data(SHA256.hash(data: requirementsBlob)),                            // -2
                infoPlistData.flatMap { $0.isEmpty ? nil : $0 }
                    .map { Data(SHA256.hash(data: $0)) } ?? zeroHash                  // -1
            ]
        } else if codeResourcesData?.isEmpty == false || infoPlistData?.isEmpty == false {
            specialSlots = [
                codeResourcesData.flatMap { $0.isEmpty ? nil : $0 }
                    .map { Data(SHA256.hash(data: $0)) } ?? zeroHash,                  // -3
                Data(SHA256.hash(data: requirementsBlob)),                            // -2
                infoPlistData.flatMap { $0.isEmpty ? nil : $0 }
                    .map { Data(SHA256.hash(data: $0)) } ?? zeroHash                   // -1
            ]
        } else {
            specialSlots = [
                Data(SHA256.hash(data: requirementsBlob)),                            // -2
                zeroHash                                                              // -1
            ]
        }

        let nSpecial = UInt32(specialSlots.count)
        let nPages = (codeLimit + codeSignPageSizeBytes - 1) / codeSignPageSizeBytes
        let identBytes = Data(identifier.utf8) + Data([0])
        let teamBytes = teamID.isEmpty ? Data() : (Data(teamID.utf8) + Data([0]))

        let headerSize = 88 // CS_CodeDirectory v0x20400
        let identOffset = UInt32(headerSize)
        let teamOffset = teamID.isEmpty ? UInt32(0) : UInt32(headerSize + identBytes.count)
        let rawStringsEnd = headerSize + identBytes.count + teamBytes.count
        let hashOffset = UInt32(rawStringsEnd + Int(nSpecial) * 32)
        let totalLength = Int(hashOffset) + nPages * 32

        var cd = Data(capacity: totalLength)
        KlyxASN1.appendBE32(0xFADE_0C02, to: &cd)                         // magic
        KlyxASN1.appendBE32(UInt32(totalLength), to: &cd)                 // length
        KlyxASN1.appendBE32(0x0002_0400, to: &cd)                         // version
        KlyxASN1.appendBE32(0x0000_0000, to: &cd)                         // flags
        KlyxASN1.appendBE32(hashOffset, to: &cd)                          // hashOffset
        KlyxASN1.appendBE32(identOffset, to: &cd)                         // identOffset
        KlyxASN1.appendBE32(nSpecial, to: &cd)                            // nSpecialSlots
        KlyxASN1.appendBE32(UInt32(nPages), to: &cd)                      // nCodeSlots
        KlyxASN1.appendBE32(UInt32(codeLimit), to: &cd)                   // codeLimit
        cd.append(32)                                                     // hashSize (SHA-256)
        cd.append(2)                                                      // hashType (CS_HASHTYPE_SHA256)
        cd.append(0)                                                      // platform
        cd.append(codeSignPageSizeShift)                                  // pageSize (1 << 12 == 4096)
        KlyxASN1.appendBE32(0, to: &cd)                                   // spare2
        KlyxASN1.appendBE32(0, to: &cd)                                   // scatterOffset
        KlyxASN1.appendBE32(teamOffset, to: &cd)                          // teamOffset
        KlyxASN1.appendBE32(0, to: &cd)                                   // spare3
        KlyxASN1.appendBE64(0, to: &cd)                                   // codeLimit64
        KlyxASN1.appendBE64(execSegBase, to: &cd)                         // execSegBase
        KlyxASN1.appendBE64(execSegLimit, to: &cd)                        // execSegLimit
        KlyxASN1.appendBE64(isMainExecutable ? 1 : 0, to: &cd)            // execSegFlags

        cd.append(identBytes)
        cd.append(teamBytes)
        for slotDigest in specialSlots {
            cd.append(slotDigest)
        }
        for pageIdx in 0..<nPages {
            let pageStart = pageIdx * codeSignPageSizeBytes
            let pageEnd = min(codeLimit, pageStart + codeSignPageSizeBytes)
            let pageDigest = SHA256.hash(data: machOBytes[pageStart..<pageEnd])
            cd.append(contentsOf: pageDigest)
        }
        return cd
    }

    static func buildSuperBlob(
        codeDirectory: Data,
        requirementsBlob: Data,
        xmlEntitlementsBlob: Data?,
        derEntitlementsBlob: Data?,
        identity: KlyxSigningIdentity
    ) throws -> Data {
        let xmlEntitlements = xmlEntitlementsBlob.flatMap { $0.isEmpty ? nil : $0 }
        let derEntitlements = derEntitlementsBlob.flatMap { $0.isEmpty ? nil : $0 }
        let cmsBlob = try CMSBuilder.buildDetachedCMSBlobWrapper(
            codeDirectory: codeDirectory,
            leafCertificateDER: identity.certificateDER,
            certificateChainDER: identity.certificateChainDER,
            isECDSA: identity.isECDSA,
            signAttributes: { try identity.signCMSAttributes($0) }
        )

        var entries: [(slot: UInt32, blob: Data)] = [
            (0x0000_0000, codeDirectory),
            (0x0000_0002, requirementsBlob)
        ]
        if let xmlEntitlements {
            entries.append((0x0000_0005, xmlEntitlements))
        }
        if let derEntitlements {
            entries.append((0x0000_0007, derEntitlements))
        }
        entries.append((0x0001_0000, cmsBlob))

        let tableHeaderLen = 12 + entries.count * 8
        let totalLen = tableHeaderLen + entries.reduce(0) { $0 + $1.blob.count }

        var superBlob = Data(capacity: totalLen)
        KlyxASN1.appendBE32(0xFADE_0CC0, to: &superBlob)
        KlyxASN1.appendBE32(UInt32(totalLen), to: &superBlob)
        KlyxASN1.appendBE32(UInt32(entries.count), to: &superBlob)

        var runningOffset = UInt32(tableHeaderLen)
        for entry in entries {
            KlyxASN1.appendBE32(entry.slot, to: &superBlob)
            KlyxASN1.appendBE32(runningOffset, to: &superBlob)
            runningOffset += UInt32(entry.blob.count)
        }
        for entry in entries {
            superBlob.append(entry.blob)
        }
        return superBlob
    }
}
