//
//  Compat.swift
//  KlyxSign
//
//  Small shims required because the merged target compiles KlyxSandbox and
//  KlyxSignerUI into one module.
//
//  1. UTType.mobileprovision
//     KlyxSignerUI's SayoSignApp.swift declares `extension UTType { static let ipa … deb …
//     mobileprovision }`. That file is excluded from the target (it is an @main-bearing
//     host shell and must not compete with KlyxSignApp.swift), which also removes its
//     UTType members. LiveContainer's own `extension UTType` in
//     LiveContainerSwiftUI/Utilities/Shared.swift supplies ipa/tipa/dylib/deb/lcFramework/p12,
//     so the only missing member is `mobileprovision`. Found by diffing the two extensions.
//
//  2. File type registry
//     The vendored Info.plists declare document types with UTIs that must resolve to
//     actual exported types. KlyxSign/Config/Info.plist owns that declaration; nothing
//     to do in code beyond the member above.
//

import UniformTypeIdentifiers

extension UTType {
    /// Was provided by KlyxSignerUI/Sources/SayoSignApp.swift (excluded from the target).
    static let mobileprovision = UTType(filenameExtension: "mobileprovision") ?? .data
    /// Portable per-guest container sandbox archive (`.klyxappbackup`).
    static let klyxAppBackup = UTType(filenameExtension: "klyxappbackup") ?? .archive
}
