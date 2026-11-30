//
//  CodeSignerHelpers.swift
//  KlyxSign/Services/Signing
//
//  Tweak dylib/framework/deb stager, CydiaSubstrate -> KlyxSubstrate load-command
//  rewriter, nested bundle identifier remapper, and Mach-O C buffer adapters for
//  `CodeSignerService`.
//

import CryptoKit
import Foundation

extension CodeSignerService {

    private static let substrateInstallPath = "@rpath/KlyxSubstrate.framework/KlyxSubstrate"
    private static let legacySubstrateNames = [
        "/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate",
        "@rpath/CydiaSubstrate.framework/CydiaSubstrate",
        "/usr/lib/libsubstrate.dylib"
    ]

    static func stageAndInjectTweaks(
        tweakURLs: [URL],
        appBundleURL: URL,
        mainBinaryURL: URL
    ) throws {
        let fm = FileManager.default
        let frameworksDir = appBundleURL.appendingPathComponent("Frameworks", isDirectory: true)
        try fm.createDirectory(at: frameworksDir, withIntermediateDirectories: true)

        stageHostKlyxSubstrateIfNeeded(into: frameworksDir)

        var installPathsToInject: [String] = []
        let debScratchRoot = fm.temporaryDirectory.appendingPathComponent(
            "klyx-tweaks-\(UUID().uuidString)",
            isDirectory: true
        )
        defer { try? fm.removeItem(at: debScratchRoot) }

        for (index, tweakURL) in tweakURLs.enumerated() {
            let ext = tweakURL.pathExtension.lowercased()
            if ext == "deb" {
                let singleOut = debScratchRoot.appendingPathComponent("deb-\(index)", isDirectory: true)
                try ArchiveExtractor.extractDeb(at: tweakURL, to: singleOut)
                let artifacts = ArchiveExtractor.collectTweakArtifacts(in: singleOut)
                for artifactURL in artifacts {
                    let installPath = try copyAndPatchTweakArtifact(artifactURL, into: frameworksDir)
                    installPathsToInject.append(installPath)
                }
            } else if ext == "dylib" || ext == "framework" {
                let installPath = try copyAndPatchTweakArtifact(tweakURL, into: frameworksDir)
                installPathsToInject.append(installPath)
            }
        }

        for loadPath in installPathsToInject {
            try injectLoadDylib(path: loadPath, intoMachOAt: mainBinaryURL)
        }
    }

    private static func copyAndPatchTweakArtifact(
        _ artifactURL: URL,
        into frameworksDir: URL
    ) throws -> String {
        let fm = FileManager.default
        let destURL = frameworksDir.appendingPathComponent(artifactURL.lastPathComponent)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: artifactURL, to: destURL)

        if destURL.pathExtension.lowercased() == "framework" {
            let infoURL = destURL.appendingPathComponent("Info.plist")
            let execName = (loadPropertyListDict(at: infoURL)?["CFBundleExecutable"] as? String)
                ?? destURL.deletingPathExtension().lastPathComponent
            let binURL = destURL.appendingPathComponent(execName)
            if fm.fileExists(atPath: binURL.path) {
                rewriteSubstrateLoadCommands(at: binURL)
            }
            return "@executable_path/Frameworks/\(destURL.lastPathComponent)/\(execName)"
        } else {
            rewriteSubstrateLoadCommands(at: destURL)
            return "@executable_path/Frameworks/\(destURL.lastPathComponent)"
        }
    }

    private static func stageHostKlyxSubstrateIfNeeded(into frameworksDir: URL) {
        let fm = FileManager.default
        let destSubstrate = frameworksDir.appendingPathComponent("KlyxSubstrate.framework", isDirectory: true)
        guard !fm.fileExists(atPath: destSubstrate.path) else { return }

        let candidates: [URL?] = [
            Bundle.main.privateFrameworksURL?.appendingPathComponent("KlyxSubstrate.framework"),
            Bundle.main.bundleURL.appendingPathComponent("Frameworks/KlyxSubstrate.framework")
        ]
        for candidate in candidates.compactMap({ $0 }) where fm.fileExists(atPath: candidate.path) {
            try? fm.copyItem(at: candidate, to: destSubstrate)
            return
        }
    }

    private static func rewriteSubstrateLoadCommands(at machOURL: URL) {
        guard var raw = try? Data(contentsOf: machOURL), !raw.isEmpty else {
            return
        }
        let rawCount = raw.count
        var changed = false
        for legacyPath in legacySubstrateNames {
            let status = raw.withUnsafeMutableBytes { rawBuf -> KlyxMachOStatus in
                guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return KLYX_MACHO_ERR_INVALID_ARG
                }
                return legacyPath.withCString { oldCStr in
                    substrateInstallPath.withCString { newCStr in
                        klyx_macho_rewrite_dylib(ptr, rawCount, oldCStr, newCStr)
                    }
                }
            }
            if status == KLYX_MACHO_OK {
                changed = true
            }
        }
        if changed {
            try? raw.write(to: machOURL, options: [.atomic])
        }
    }

    static func injectLoadDylib(path: String, intoMachOAt binaryURL: URL) throws {
        var mutable = try Data(contentsOf: binaryURL)
        let length = mutable.count
        let status = mutable.withUnsafeMutableBytes { rawBuf -> KlyxMachOStatus in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return KLYX_MACHO_ERR_INVALID_ARG
            }
            return path.withCString { cPath in
                klyx_macho_inject_dylib(ptr, length, cPath, false)
            }
        }
        guard status == KLYX_MACHO_OK else {
            let reason = String(cString: klyx_macho_status_string(status))
            throw KlyxSigningError.tweakInjectionFailed(
                "Core/KlyxMachO returned code \(status) (\(reason)) while injecting '\(path)' into \(binaryURL.path)."
            )
        }
        try mutable.write(to: binaryURL, options: [.atomic])
    }

    static func remapNestedBundleIdentifiers(
        in appBundleURL: URL,
        oldRootID: String,
        newRootID: String
    ) throws {
        guard let enumerator = FileManager.default.enumerator(
            at: appBundleURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for case let candidateURL as URL in enumerator {
            let ext = candidateURL.pathExtension.lowercased()
            guard ext == "appex" || ext == "app" || ext == "xpc" else { continue }
            let infoURL = candidateURL.appendingPathComponent("Info.plist")
            guard var dict = loadPropertyListDict(at: infoURL),
                  let currentID = dict["CFBundleIdentifier"] as? String else {
                continue
            }
            var mutated = false
            if let remapped = remappedNestedIdentifier(currentID, oldRootID: oldRootID, newRootID: newRootID) {
                dict["CFBundleIdentifier"] = remapped
                mutated = true
            }
            if let wkCompanion = dict["WKCompanionAppBundleIdentifier"] as? String,
               let remapped = remappedNestedIdentifier(wkCompanion, oldRootID: oldRootID, newRootID: newRootID) {
                dict["WKCompanionAppBundleIdentifier"] = remapped
                mutated = true
            }
            if var nsExt = dict["NSExtension"] as? [String: Any],
               var extAttrs = nsExt["NSExtensionAttributes"] as? [String: Any],
               let wkAppID = extAttrs["WKAppBundleIdentifier"] as? String,
               let remapped = remappedNestedIdentifier(wkAppID, oldRootID: oldRootID, newRootID: newRootID) {
                extAttrs["WKAppBundleIdentifier"] = remapped
                nsExt["NSExtensionAttributes"] = extAttrs
                dict["NSExtension"] = nsExt
                mutated = true
            }
            if mutated {
                try savePropertyListDict(dict, to: infoURL)
            }
        }
    }

    private static func remappedNestedIdentifier(_ identifier: String,
                                                 oldRootID: String,
                                                 newRootID: String) -> String? {
        let targetIsNestedUnderSource = newRootID.hasPrefix(oldRootID + ".")
        if targetIsNestedUnderSource,
           (identifier == newRootID || identifier.hasPrefix(newRootID + ".")) {
            return nil
        }
        if identifier == oldRootID { return newRootID }
        guard identifier.hasPrefix(oldRootID + ".") else { return nil }
        return newRootID + String(identifier.dropFirst(oldRootID.count))
    }

    // MARK: - C Mach-O Buffer & Plist Utilities

    struct PreparedMachOSlice {
        var prepared: Data
        let codeLimit: Int
        let info: KlyxMachOSliceInfo
    }

    static func prepareSliceBuffer(
        sliceData: Data,
        superblobReserve: Int
    ) throws -> PreparedMachOSlice {
        var outPtr: UnsafeMutablePointer<UInt8>?
        var outCodeLimit = 0
        var outTotalSize = 0

        let prepStatus = sliceData.withUnsafeBytes { rawBuf -> KlyxMachOStatus in
            guard let srcPtr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return KLYX_MACHO_ERR_INVALID_ARG
            }
            return klyx_macho_prepare_slice_signature(
                srcPtr,
                sliceData.count,
                superblobReserve,
                &outPtr,
                &outCodeLimit,
                &outTotalSize
            )
        }
        guard prepStatus == KLYX_MACHO_OK, let validPtr = outPtr else {
            let reason = String(cString: klyx_macho_status_string(prepStatus))
            throw KlyxSigningError.invalidMachO(
                "Core/KlyxMachO returned code \(prepStatus) (\(reason)) while preparing Mach-O signature layout."
            )
        }
        defer { klyx_macho_free(validPtr) }

        var info = KlyxMachOSliceInfo()
        let inspectStatus = klyx_macho_inspect_slice(validPtr, outTotalSize, 0, &info)
        guard inspectStatus == KLYX_MACHO_OK else {
            let reason = String(cString: klyx_macho_status_string(inspectStatus))
            throw KlyxSigningError.invalidMachO(
                "Core/KlyxMachO returned code \(inspectStatus) (\(reason)) while validating the prepared Mach-O slice."
            )
        }
        let preparedData = Data(bytes: validPtr, count: outTotalSize)
        return PreparedMachOSlice(prepared: preparedData, codeLimit: outCodeLimit, info: info)
    }

    static func assembleUniversalBinary(
        originalFat: Data,
        signedSlices: [Data]
    ) throws -> Data {
        var rawPointers: [UnsafePointer<UInt8>?] = []
        var sizes: [Int] = []
        var pinnedBuffers: [UnsafeMutablePointer<UInt8>] = []
        defer {
            for ptr in pinnedBuffers {
                ptr.deallocate()
            }
        }
        for slice in signedSlices {
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: max(1, slice.count))
            slice.copyBytes(to: buf, count: slice.count)
            pinnedBuffers.append(buf)
            rawPointers.append(UnsafePointer(buf))
            sizes.append(slice.count)
        }

        var outFatPtr: UnsafeMutablePointer<UInt8>?
        var outFatLen = 0
        let status = originalFat.withUnsafeBytes { origRaw -> KlyxMachOStatus in
            guard let origBase = origRaw.bindMemory(to: UInt8.self).baseAddress else {
                return KLYX_MACHO_ERR_INVALID_ARG
            }
            return rawPointers.withUnsafeBufferPointer { ptrArray in
                sizes.withUnsafeBufferPointer { sizeArray in
                    klyx_macho_reassemble_fat(
                        origBase,
                        originalFat.count,
                        ptrArray.baseAddress,
                        sizeArray.baseAddress,
                        signedSlices.count,
                        &outFatPtr,
                        &outFatLen
                    )
                }
            }
        }
        guard status == KLYX_MACHO_OK, let validFat = outFatPtr else {
            let reason = String(cString: klyx_macho_status_string(status))
            throw KlyxSigningError.invalidMachO(
                "Core/KlyxMachO returned code \(status) (\(reason)) while reassembling the universal FAT Mach-O."
            )
        }
        defer { klyx_macho_free(validFat) }
        return Data(bytes: validFat, count: outFatLen)
    }

    static func loadPropertyListDict(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
              let dict = plist as? [String: Any] else {
            return nil
        }
        return dict
    }

    static func savePropertyListDict(_ dict: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: url, options: [.atomic])
    }

    // MARK: - Single / Universal Mach-O Two-Pass Signer

    static func signMachOFile(at binaryURL: URL, input: MachOSignInput) throws -> Data {
        do {
            return try signMachOFileContents(at: binaryURL, input: input)
        } catch let details as SigningFailureDetails {
            throw details
        } catch {
            throw SigningFailureDetails(
                path: binaryURL.path,
                bundleID: input.identifier,
                detail: error.localizedDescription
            )
        }
    }

    private static func signMachOFileContents(at binaryURL: URL, input: MachOSignInput) throws -> Data {
        let originalBytes = try Data(contentsOf: binaryURL)
        var sliceCount: UInt32 = 0
        let countStatus = originalBytes.withUnsafeBytes { rawBuf -> KlyxMachOStatus in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                return KLYX_MACHO_ERR_INVALID_ARG
            }
            return klyx_macho_slice_count(ptr, originalBytes.count, &sliceCount)
        }
        guard countStatus == KLYX_MACHO_OK, sliceCount > 0 else {
            let reason = String(cString: klyx_macho_status_string(countStatus))
            throw KlyxSigningError.invalidMachO(
                "Core/KlyxMachO returned code \(countStatus) (\(reason)) while counting slices in \(binaryURL.lastPathComponent)."
            )
        }

        let isFatContainer = isUniversalMachOHeader(originalBytes)
        var signedSlices: [Data] = []
        var primaryCDHash20 = Data(count: 20)

        for idx in 0..<sliceCount {
            var sliceInfo = KlyxMachOSliceInfo()
            let infoStatus = originalBytes.withUnsafeBytes { rawBuf -> KlyxMachOStatus in
                guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else {
                    return KLYX_MACHO_ERR_INVALID_ARG
                }
                return klyx_macho_inspect_slice(ptr, originalBytes.count, idx, &sliceInfo)
            }
            guard infoStatus == KLYX_MACHO_OK else {
                let reason = String(cString: klyx_macho_status_string(infoStatus))
                throw KlyxSigningError.invalidMachO(
                    "Core/KlyxMachO returned code \(infoStatus) (\(reason)) while inspecting slice \(idx) in \(binaryURL.lastPathComponent)."
                )
            }
            let start = sliceInfo.slice_offset
            let end = start + sliceInfo.slice_size
            guard end <= originalBytes.count else {
                throw KlyxSigningError.invalidMachO("Truncated FAT slice in \(binaryURL.lastPathComponent).")
            }
            let sliceInput = Data(originalBytes[start..<end])
            let sliceParams = MachOSignInput(
                identifier: input.identifier,
                teamID: input.teamID,
                isMainExecutable: input.isMainExecutable && (sliceInfo.filetype == KLYX_MH_EXECUTE),
                infoPlistData: input.infoPlistData,
                codeResourcesData: input.codeResourcesData,
                entitlements: input.entitlements,
                identity: input.identity
            )
            let (signedSlice, cdHash20) = try signSingleMachOSlice(
                sliceInput,
                input: sliceParams
            )
            if idx == 0 || sliceInfo.cputype == KLYX_CPU_TYPE_ARM64 {
                primaryCDHash20 = cdHash20
            }
            signedSlices.append(signedSlice)
        }

        let finalData = isFatContainer
            ? try assembleUniversalBinary(originalFat: originalBytes, signedSlices: signedSlices)
            : signedSlices[0]
        try finalData.write(to: binaryURL, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
        return primaryCDHash20
    }

    private static func isUniversalMachOHeader(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        let magicBE = (UInt32(data[0]) << 24)
            | (UInt32(data[1]) << 16)
            | (UInt32(data[2]) << 8)
            | UInt32(data[3])
        return magicBE == KLYX_FAT_MAGIC || magicBE == KLYX_FAT_MAGIC_64
    }

    private static func signSingleMachOSlice(
        _ sliceData: Data,
        input: MachOSignInput
    ) throws -> (signedSlice: Data, cdHash20: Data) {
        let reqBlob = CMSBuilder.emptyRequirementsBlob()
        let normalizedEntitlements = CMSBuilder.normalizedEntitlements(input.entitlements)
        let xmlEntBlob: Data?
        let derEntBlob: Data?
        if let normalizedEntitlements {
            xmlEntBlob = try CMSBuilder.encodeXMLEntitlementsBlob(normalizedEntitlements)
            derEntBlob = CMSBuilder.encodeDEREntitlementsBlob(normalizedEntitlements)
        } else {
            xmlEntBlob = nil
            derEntBlob = nil
        }

        // Pass 1: Determine exact SuperBlob size so LC_CODE_SIGNATURE in Page 0 is finalized first.
        let probe = try prepareSliceBuffer(sliceData: sliceData, superblobReserve: 4096)
        let probeCD = buildCodeDirectoryForSlice(
            slice: probe,
            input: input,
            requirementsBlob: reqBlob,
            xmlEntitlementsBlob: xmlEntBlob,
            derEntitlementsBlob: derEntBlob
        )
        let probeSuper = try buildSuperBlob(
            codeDirectory: probeCD,
            requirementsBlob: reqBlob,
            xmlEntitlementsBlob: xmlEntBlob,
            derEntitlementsBlob: derEntBlob,
            identity: input.identity
        )
        let reservedBytes = input.identity.isECDSA ? (probeSuper.count + 8) : probeSuper.count

        // Pass 2: Finalize Page 0 with exact `reservedBytes`, hash real code pages, and embed SuperBlob.
        var finalSlice = try prepareSliceBuffer(sliceData: sliceData, superblobReserve: reservedBytes)
        let finalCD = buildCodeDirectoryForSlice(
            slice: finalSlice,
            input: input,
            requirementsBlob: reqBlob,
            xmlEntitlementsBlob: xmlEntBlob,
            derEntitlementsBlob: derEntBlob
        )
        let finalSuper = try buildSuperBlob(
            codeDirectory: finalCD,
            requirementsBlob: reqBlob,
            xmlEntitlementsBlob: xmlEntBlob,
            derEntitlementsBlob: derEntBlob,
            identity: input.identity
        )

        let totalSize = finalSlice.prepared.count
        let codeLimit = finalSlice.codeLimit
        let writeStatus = finalSlice.prepared.withUnsafeMutableBytes { dstRaw -> KlyxMachOStatus in
            guard let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress else {
                return KLYX_MACHO_ERR_INVALID_ARG
            }
            return finalSuper.withUnsafeBytes { superRaw -> KlyxMachOStatus in
                guard let superPtr = superRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return KLYX_MACHO_ERR_INVALID_ARG
                }
                return klyx_macho_write_superblob(dstPtr, totalSize, codeLimit, superPtr, finalSuper.count)
            }
        }
        guard writeStatus == KLYX_MACHO_OK else {
            let reason = String(cString: klyx_macho_status_string(writeStatus))
            throw KlyxSigningError.invalidMachO(
                "Core/KlyxMachO returned code \(writeStatus) (\(reason)) while writing the SuperBlob into reserved __LINKEDIT space."
            )
        }

        let cdHash20 = Data(SHA256.hash(data: finalCD).prefix(20))
        return (finalSlice.prepared, cdHash20)
    }

    private static func buildCodeDirectoryForSlice(
        slice: PreparedMachOSlice,
        input: MachOSignInput,
        requirementsBlob: Data,
        xmlEntitlementsBlob: Data?,
        derEntitlementsBlob: Data?
    ) -> Data {
        buildCodeDirectory(
            machOBytes: Data(slice.prepared.prefix(slice.codeLimit)),
            codeLimit: slice.codeLimit,
            identifier: input.identifier,
            teamID: input.teamID,
            execSegBase: slice.info.text_fileoff,
            execSegLimit: slice.info.text_filesize,
            isMainExecutable: input.isMainExecutable,
            infoPlistData: input.infoPlistData,
            requirementsBlob: requirementsBlob,
            codeResourcesData: input.codeResourcesData,
            xmlEntitlementsBlob: xmlEntitlementsBlob,
            derEntitlementsBlob: derEntitlementsBlob
        )
    }
}
