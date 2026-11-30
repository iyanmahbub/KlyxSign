//
//  CodeSignerHelpers+CodeDirectory.swift
//  KlyxSign/Services/Signing
//
//  Builds a serialized CodeDirectory from the prepared Mach-O slice.
//

import Foundation

extension CodeSignerService {

    static func buildCodeDirectoryForSlice(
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
