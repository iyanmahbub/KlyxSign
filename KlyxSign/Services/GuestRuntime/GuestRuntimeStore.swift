//
//  GuestRuntimeStore.swift
//  KlyxSign/Services/GuestRuntime
//
//  First-party Swift manager for installing, enumerating, signing, and launching
//  guest `.app` containers via `Core/KlyxGuestRuntime`.
//

import Foundation
import KlyxShared
import Security
import UIKit

enum GuestRuntimeError: LocalizedError {
    case archiveExtractionFailed(Int32)
    case missingPayloadAppBundle
    case invalidGuestBundle
    case missingExecutable

    var errorDescription: String? {
        switch self {
        case let .archiveExtractionFailed(code):
            return "Failed extracting IPA archive (code \(code))."
        case .missingPayloadAppBundle:
            return "Archive did not contain a valid Payload/*.app bundle."
        case .invalidGuestBundle:
            return "Guest application Info.plist could not be parsed."
        case .missingExecutable:
            return "Guest application bundle is missing its Mach-O executable."
        }
    }
}

@MainActor
final class GuestRuntimeStore: ObservableObject {

    static let shared = GuestRuntimeStore()

    @Published private(set) var apps: [GuestAppInfo] = []
    @Published private(set) var hiddenApps: [GuestAppInfo] = []

    var allApps: [GuestAppInfo] {
        apps + hiddenApps
    }

    init() {
        GuestContainerPaths.ensureDirectoriesExist()
    }

    func reloadFromDisk() {
        GuestContainerPaths.ensureDirectoriesExist()
        let fm = FileManager.default
        var visible: [GuestAppInfo] = []
        var hidden: [GuestAppInfo] = []

        var roots: [(url: URL, isShared: Bool)] = [(GuestContainerPaths.bundlePath, false)]
        let sharedURL = GuestContainerPaths.sharedBundlePath
        if sharedURL.standardizedFileURL != GuestContainerPaths.bundlePath.standardizedFileURL {
            roots.append((sharedURL, true))
        }

        for root in roots {
            guard let items = try? fm.contentsOfDirectory(
                at: root.url,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            let sortedItems = items
                .filter { $0.pathExtension.lowercased() == "app" }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

            for item in sortedItems {
                guard let info = GuestAppInfo(bundlePath: item.path, isShared: root.isShared) else {
                    continue
                }
                if info.isHidden {
                    hidden.append(info)
                } else {
                    visible.append(info)
                }
            }
        }

        self.apps = visible
        self.hiddenApps = hidden
    }

    func installPackage(from packageURL: URL) async throws -> GuestAppInfo {
        GuestContainerPaths.ensureDirectoriesExist()
        let accessed = packageURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                packageURL.stopAccessingSecurityScopedResource()
            }
        }

        let stagingDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("klyx-guest-install-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stagingDir)
        }

        let sourceAppURL: URL
        if packageURL.pathExtension.lowercased() == "app" {
            sourceAppURL = packageURL
        } else {
            sourceAppURL = try await Task.detached(priority: .userInitiated) {
                try ArchiveExtractor.extractIPA(at: packageURL, to: stagingDir)
            }.value
        }

        let baseName = sourceAppURL.deletingPathExtension().lastPathComponent
        var candidateName = "\(baseName).app"
        var suffix = 2
        while FileManager.default.fileExists(
            atPath: GuestContainerPaths.bundlePath.appendingPathComponent(candidateName).path
        ) {
            candidateName = "\(baseName)-\(suffix).app"
            suffix += 1
        }

        let destinationURL = GuestContainerPaths.bundlePath.appendingPathComponent(candidateName, isDirectory: true)
        try FileManager.default.copyItem(at: sourceAppURL, to: destinationURL)

        guard let installed = GuestAppInfo(bundlePath: destinationURL.path, isShared: false) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw GuestRuntimeError.invalidGuestBundle
        }

        if let execName = installed.executableName(), !execName.isEmpty {
            let execPath = destinationURL.appendingPathComponent(execName).path
            _ = execPath.withCString { klyx_macho_patch_file_to_dylib($0) }
        }

        _ = installed.resolvedDataUUID()
        provisionSandboxDirectories(for: installed)
        try? await signGuestBundleIfConfigured(at: destinationURL)
        installed.save()
        reloadFromDisk()
        return installed
    }

    func importTweakFile(from fileURL: URL) throws {
        GuestContainerPaths.ensureDirectoriesExist()
        let accessed = fileURL.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }
        let destination = GuestContainerPaths.tweakPath.appendingPathComponent(fileURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: fileURL, to: destination)
    }

    func launchApp(_ appInfo: GuestAppInfo, bypassTweaks: Bool = false) async throws {
        guard let execName = appInfo.executableName(), !execName.isEmpty else {
            throw GuestRuntimeError.missingExecutable
        }
        let execURL = appInfo.bundleURL.appendingPathComponent(execName)
        guard FileManager.default.fileExists(atPath: execURL.path) else {
            throw GuestRuntimeError.missingExecutable
        }

        provisionSandboxDirectories(for: appInfo)
        _ = execURL.path.withCString { klyx_macho_patch_file_to_dylib($0) }
        try? await signGuestBundleIfConfigured(at: appInfo.bundleURL)

        let sandboxRoot = appInfo.sandboxRootURL()
        let containerID = appInfo.resolvedDataUUID()
        let tweakPaths = bypassTweaks ? [] : collectEnabledTweakDylibs(for: appInfo)
        let bundleID = appInfo.bundleIdentifier() ?? appInfo.relativeBundlePath

        KlyxScheduleGuestLaunch(
            appInfo.bundleURL.path,
            bundleID,
            sandboxRoot.path,
            containerID,
            tweakPaths,
            bypassTweaks || appInfo.dontLoadTweakLoader || appInfo.dontInjectTweakLoader
        )

        if let reentryURL = URL(string: "\(Klyx.urlScheme)://guest-launch") {
            UIApplication.shared.open(reentryURL, options: [:]) { opened in
                if opened {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        exit(0)
                    }
                }
            }
        }
    }

    func clearSandboxData(for appInfo: GuestAppInfo) throws {
        let sandboxURL = appInfo.sandboxRootURL()
        if FileManager.default.fileExists(atPath: sandboxURL.path) {
            try FileManager.default.removeItem(at: sandboxURL)
        }
        provisionSandboxDirectories(for: appInfo)
    }

    func removeApp(_ appInfo: GuestAppInfo, deleteData: Bool) throws {
        if deleteData {
            let sandboxURL = appInfo.sandboxRootURL()
            if FileManager.default.fileExists(atPath: sandboxURL.path) {
                try FileManager.default.removeItem(at: sandboxURL)
            }
        }
        if FileManager.default.fileExists(atPath: appInfo.bundleURL.path) {
            try FileManager.default.removeItem(at: appInfo.bundleURL)
        }
        reloadFromDisk()
    }

    func setSharedState(_ shouldShare: Bool, for appInfo: GuestAppInfo) throws {
        guard appInfo.isShared != shouldShare else { return }
        let fm = FileManager.default
        let oldSandbox = appInfo.sandboxRootURL()

        let targetAppsRoot = shouldShare ? GuestContainerPaths.sharedBundlePath : GuestContainerPaths.bundlePath
        let targetDataRoot = shouldShare ? GuestContainerPaths.sharedDataPath : GuestContainerPaths.dataPath
        try fm.createDirectory(at: targetAppsRoot, withIntermediateDirectories: true)
        try fm.createDirectory(at: targetDataRoot, withIntermediateDirectories: true)

        let newBundleURL = targetAppsRoot.appendingPathComponent(appInfo.relativeBundlePath, isDirectory: true)
        if newBundleURL.standardizedFileURL != appInfo.bundleURL.standardizedFileURL {
            if fm.fileExists(atPath: newBundleURL.path) {
                try fm.removeItem(at: newBundleURL)
            }
            try fm.moveItem(at: appInfo.bundleURL, to: newBundleURL)
        }

        let uuid = appInfo.resolvedDataUUID()
        let newSandbox = targetDataRoot.appendingPathComponent(uuid, isDirectory: true)
        if fm.fileExists(atPath: oldSandbox.path),
           oldSandbox.standardizedFileURL != newSandbox.standardizedFileURL {
            if fm.fileExists(atPath: newSandbox.path) {
                try fm.removeItem(at: newSandbox)
            }
            try fm.moveItem(at: oldSandbox, to: newSandbox)
        }

        if let reloaded = GuestAppInfo(bundlePath: newBundleURL.path, isShared: shouldShare) {
            reloaded.isShared = shouldShare
            reloaded.save()
        }
        reloadFromDisk()
    }

    // MARK: - Helpers

    private func provisionSandboxDirectories(for appInfo: GuestAppInfo) {
        let root = appInfo.sandboxRootURL()
        let subpaths = [
            "Documents",
            "Library/Preferences",
            "Library/Caches",
            "Library/Application Support",
            "tmp"
        ]
        for sub in subpaths {
            try? FileManager.default.createDirectory(
                at: root.appendingPathComponent(sub, isDirectory: true),
                withIntermediateDirectories: true
            )
        }
    }

    private func collectEnabledTweakDylibs(for appInfo: GuestAppInfo) -> [String] {
        let fm = FileManager.default
        let baseTweaks = appInfo.isShared ? GuestContainerPaths.sharedTweakPath : GuestContainerPaths.tweakPath
        var scanDirs: [URL] = [baseTweaks]
        if let folder = appInfo.tweakFolder, !folder.isEmpty {
            scanDirs.append(baseTweaks.appendingPathComponent(folder, isDirectory: true))
        }

        var dylibs: [String] = []
        for dir in scanDirs {
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for file in files where file.pathExtension.lowercased() == "dylib" {
                if !dylibs.contains(file.path) {
                    dylibs.append(file.path)
                }
            }
        }
        return dylibs.sorted()
    }
}

private extension GuestRuntimeStore {

    func signGuestBundleIfConfigured(at appBundleURL: URL) async throws {
        guard let resolved = try resolveGuestSigningMaterial() else {
            return
        }
        let options = KlyxBundleSignOptions(
            bundleIDOverride: nil,
            overrideEntitlementsURL: nil,
            tweakURLs: [],
            compressionLevel: 0,
            progressHandler: nil
        )
        try await Task.detached(priority: .userInitiated) {
            try CodeSignerService.signAppBundle(
                at: appBundleURL,
                profileData: resolved.profileData,
                identity: resolved.identity,
                options: options
            )
        }.value
    }

    func resolveGuestSigningMaterial() throws -> (identity: KlyxSigningIdentity, profileData: Data?)? {
        if let synced = try resolveSyncedKeychainIdentity() {
            return synced
        }
        let state = AppState.shared
        guard let selectedID = state.settings.selectedCertificate,
              let cert = state.certificates.first(where: { $0.id == selectedID && !$0.isExpired }) else {
            return nil
        }
        if cert.fromAppleID {
            let resolved = try state.identity(for: cert)
            let metadata = try X509CertificateInspector.parseMetadata(from: resolved.certificate)
            let identity = KlyxSigningIdentity(
                certificateDER: resolved.certificate,
                certificateChainDER: resolved.chain,
                privateKey: resolved.key,
                customSignBlock: nil,
                metadata: metadata
            )
            return (identity, nil)
        }
        guard let files = state.certificateFiles(cert) else { return nil }
        let identity = try IdentityParser.importPKCS12(data: files.p12, password: files.password)
        return (identity, files.profile)
    }

    func resolveSyncedKeychainIdentity() throws -> (identity: KlyxSigningIdentity, profileData: Data?)? {
        guard let encoded = try DeviceOnlyEngineCredentialMaterialStore().load(),
              let plist = try? PropertyListSerialization.propertyList(from: encoded, options: [], format: nil),
              let record = plist as? [String: Any] else {
            return nil
        }
        if let p12Data = record["KlyxCertificateData"] as? Data, !p12Data.isEmpty {
            let password = (record["KlyxCertificatePassword"] as? String) ?? ""
            let identity = try IdentityParser.importPKCS12(data: p12Data, password: password)
            let profile: Data?
            if let id = AppState.shared.settings.selectedCertificate,
               let cert = AppState.shared.certificates.first(where: { $0.id == id }) {
                profile = AppState.shared.certificateFiles(cert)?.profile
            } else {
                profile = nil
            }
            return (identity, profile)
        }
        if let certDER = record["KlyxCertificateDER"] as? Data,
           let keyTag = record["KlyxCertificateKeyTag"] as? Data,
           !certDER.isEmpty, !keyTag.isEmpty,
           let secKey = Self.loadPrivateKey(forTag: keyTag) {
            let metadata = try X509CertificateInspector.parseMetadata(from: certDER)
            let identity = KlyxSigningIdentity(
                certificateDER: certDER,
                certificateChainDER: [],
                privateKey: secKey,
                customSignBlock: nil,
                metadata: metadata
            )
            return (identity, nil)
        }
        return nil
    }

    static func loadPrivateKey(forTag tag: Data) -> SecKey? {
        guard let tagString = String(data: tag, encoding: .utf8) else { return nil }
        let prefix = "com.klyxsign.appleid."
        guard tagString.hasPrefix(prefix),
              let uuid = UUID(uuidString: String(tagString.dropFirst(prefix.count))) else {
            return nil
        }
        return try? AppleAccount.loadStoredPrivateKey(for: uuid)
    }
}
