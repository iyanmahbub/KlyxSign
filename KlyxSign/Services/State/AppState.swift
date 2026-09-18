//
//  AppState.swift
//  KlyxSign/Services/State
//
//  First-party persistent state coordinator for signing identities, repository
//  subscriptions, imported library bundles, and signed IPA artifacts.
//

import Foundation
import KlyxShared
import Security
import UserNotifications

@MainActor
final class AppState: ObservableObject {

    static let shared = AppState(persistURL: Paths.stateFile)

    @Published var certificates: [StoredCertificate] = []
    @Published var sources: [RepoSource] = []
    @Published var library: [LibraryApp] = []
    @Published var signed: [SignedApp] = []
    @Published var settings: SignerSettings = SignerSettings() {
        didSet {
            save()
        }
    }

    weak var appleAccountPort: AppleAccountPort?
    weak var anisetteSourcePort: AnisetteSourcePort?

    private let persistURL: URL?
    private var isLoading = false

    private struct PersistedSnapshot: Codable {
        var certificates: [StoredCertificate] = []
        var sources: [RepoSource] = []
        var library: [LibraryApp] = []
        var signed: [SignedApp] = []
        var settings: SignerSettings = SignerSettings()
    }

    init(persistURL: URL? = nil) {
        self.persistURL = persistURL
        if let persistURL {
            load(from: persistURL)
        }
    }

    // MARK: - Persistence

    func save() {
        guard !isLoading, let persistURL else { return }
        let snapshot = PersistedSnapshot(
            certificates: certificates,
            sources: sources,
            library: library,
            signed: signed,
            settings: settings
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let encoded = try? encoder.encode(snapshot) else { return }
        let folder = persistURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? encoded.write(to: persistURL, options: .atomic)
    }

    private func load(from url: URL) {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? Data(contentsOf: url) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let decoded = try? decoder.decode(PersistedSnapshot.self, from: data) else { return }
        certificates = decoded.certificates
        sources = decoded.sources
        library = decoded.library
        signed = decoded.signed
        settings = decoded.settings
    }

    // MARK: - Certificates

    @discardableResult
    func addCertificate(p12: Data,
                        profile: Data,
                        password: String,
                        nickname: String) throws -> StoredCertificate {
        let imported = try IdentityParser.importPKCS12(data: p12, password: password)
        let parsedProfile = try IdentityParser.parseMobileProvision(profile)
        guard let profileInfo = IdentityParser.profileDetails(profile) else {
            throw KlyxSigningError.invalidProvisioningProfile("Could not decode provisioning profile.")
        }

        let id = UUID()
        let certFolder = Paths.certificates.appendingPathComponent(id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: certFolder, withIntermediateDirectories: true)

        do {
            try p12.write(to: certFolder.appendingPathComponent("cert.p12"), options: .atomic)
            try profile.write(to: certFolder.appendingPathComponent("profile.mobileprovision"), options: .atomic)
            try imported.certificateDER.write(to: certFolder.appendingPathComponent("cert.der"), options: .atomic)
        } catch {
            try? FileManager.default.removeItem(at: certFolder)
            throw error
        }

        Keychain.set(password, for: "p12.\(id.uuidString)")

        let meta = imported.metadata
        let details = CertDetails(
            commonName: meta.subjectCommonName,
            organization: meta.subjectOrganization.isEmpty
                ? parsedProfile.teamName
                : meta.subjectOrganization,
            team: meta.subjectOrganizationalUnit.isEmpty
                ? parsedProfile.teamID
                : meta.subjectOrganizationalUnit,
            serial: meta.serialHex,
            notBefore: meta.notBefore,
            notAfter: meta.notAfter
        )

        let cleanNickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let stored = StoredCertificate(
            id: id,
            nickname: cleanNickname.isEmpty ? meta.subjectCommonName : cleanNickname,
            added: Date(),
            fromAppleID: false,
            appleEmail: nil,
            details: details,
            profile: profileInfo
        )
        certificates.append(stored)
        if settings.selectedCertificate == nil {
            settings.selectedCertificate = stored.id
        }
        save()
        return stored
    }

    func registerAppleIDCertificate(_ stored: StoredCertificate,
                                    certificateDER: Data,
                                    chainDERs: [Data]) throws {
        let certFolder = Paths.certificates.appendingPathComponent(stored.id.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: certFolder, withIntermediateDirectories: true)
        try certificateDER.write(to: certFolder.appendingPathComponent("cert.der"), options: .atomic)
        if !chainDERs.isEmpty,
           let encodedChain = try? PropertyListSerialization.data(
               fromPropertyList: chainDERs,
               format: .binary,
               options: 0
           ) {
            try? encodedChain.write(to: certFolder.appendingPathComponent("chain.plist"), options: .atomic)
        }
        certificates.append(stored)
        if settings.selectedCertificate == nil {
            settings.selectedCertificate = stored.id
        }
        save()
    }

    func deleteCertificate(_ cert: StoredCertificate) {
        certificates.removeAll { $0.id == cert.id }
        Keychain.delete("p12.\(cert.id.uuidString)")
        if cert.fromAppleID {
            AppleAccount.deleteStoredPrivateKey(for: cert.id)
        }
        let certFolder = Paths.certificates.appendingPathComponent(cert.id.uuidString, isDirectory: true)
        try? FileManager.default.removeItem(at: certFolder)

        if settings.selectedCertificate == cert.id {
            settings.selectedCertificate = certificates.first?.id
        }
        save()
    }

    struct CertificateFileBundle: Sendable {
        let p12: Data
        let profile: Data
        let password: String
    }

    func certificateFiles(_ cert: StoredCertificate) -> CertificateFileBundle? {
        guard !cert.fromAppleID else { return nil }
        let certFolder = Paths.certificates.appendingPathComponent(cert.id.uuidString, isDirectory: true)
        guard let p12 = try? Data(contentsOf: certFolder.appendingPathComponent("cert.p12")),
              let profile = try? Data(contentsOf: certFolder.appendingPathComponent("profile.mobileprovision")),
              let password = Keychain.get("p12.\(cert.id.uuidString)") else {
            return nil
        }
        return CertificateFileBundle(p12: p12, profile: profile, password: password)
    }

    func identity(for cert: StoredCertificate) throws -> Identity {
        let certFolder = Paths.certificates.appendingPathComponent(cert.id.uuidString, isDirectory: true)
        if cert.fromAppleID {
            guard let leafDER = try? Data(contentsOf: certFolder.appendingPathComponent("cert.der")),
                  !leafDER.isEmpty else {
                throw KlyxSignError("Apple ID certificate DER is missing on disk.")
            }
            let key = try AppleAccount.loadStoredPrivateKey(for: cert.id)
            var chain: [Data] = []
            if let chainBytes = try? Data(contentsOf: certFolder.appendingPathComponent("chain.plist")),
               let parsed = try? PropertyListSerialization.propertyList(from: chainBytes, format: nil) as? [Data] {
                chain = parsed
            }
            return Identity(certificate: leafDER, chain: chain, key: key)
        }

        guard let files = certificateFiles(cert) else {
            throw KlyxSignError("Certificate files or Keychain password are unavailable.")
        }
        let parsed = try IdentityParser.importPKCS12(data: files.p12, password: files.password)
        guard let key = parsed.privateKey else {
            throw KlyxSignError("PKCS#12 private key could not be loaded.")
        }
        return Identity(
            certificate: parsed.certificateDER,
            chain: parsed.certificateChainDER,
            key: key
        )
    }

    // MARK: - Library & Signed Apps

    func ipaURL(_ app: SignedApp) -> URL {
        Paths.signed.appendingPathComponent(app.ipaFile)
    }

    func appURL(_ app: LibraryApp) -> URL {
        Paths.library
            .appendingPathComponent(app.id.uuidString, isDirectory: true)
            .appendingPathComponent("Payload", isDirectory: true)
            .appendingPathComponent(app.bundleFolderName, isDirectory: true)
    }

    func deleteSigned(_ app: SignedApp) {
        let fileURL = ipaURL(app)
        try? FileManager.default.removeItem(at: fileURL)
        signed.removeAll { $0.id == app.id }
        save()
    }

    // MARK: - Sources & URL Handoffs

    func addSource(_ rawURL: String) async {
        guard let normalized = SourceURLPolicy.normalize(rawURL)?.absoluteString else { return }
        guard !sources.contains(where: { $0.url.caseInsensitiveCompare(normalized) == .orderedSame }) else {
            return
        }
        let store = RepositoryCatalogStore { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = 25
            request.setValue(Klyx.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, _) = try await URLSession.shared.data(for: request)
            return data
        }
        let id = UUID()
        let now = Date()
        if let url = URL(string: normalized),
           let parsed = try? await store.fetchAndParseSource(
               url: url,
               sourceID: id,
               normalisedURL: normalized,
               rawInput: rawURL,
               timestamp: now
           ) {
            let apps = parsed.apps.compactMap { entry -> RepoApp? in
                guard let top = entry.offerings.first else { return nil }
                return RepoApp(
                    sourceID: id,
                    name: entry.name,
                    bundleID: entry.bundleIdentifier,
                    developer: entry.developerName,
                    subtitle: entry.subtitle,
                    description: entry.localizedDescription,
                    iconURL: entry.iconURL ?? "",
                    version: top.version,
                    date: top.releaseDate,
                    downloadURL: top.downloadURL,
                    sha256: top.sha256,
                    size: top.sizeBytes,
                    tint: entry.tintColorHex,
                    screenshots: entry.screenshotURLs
                )
            }
            sources.append(
                RepoSource(
                    id: id,
                    url: normalized,
                    name: parsed.sourceName,
                    iconURL: parsed.iconURL,
                    lastRefresh: now,
                    apps: apps
                )
            )
        } else {
            let fallbackName = URL(string: normalized)?.host ?? "Repository"
            sources.append(RepoSource(id: id, url: normalized, name: fallbackName, apps: []))
        }
        save()
    }

    func handleOpen(_ url: URL) {
        if url.scheme?.lowercased() == Klyx.urlScheme,
           url.host?.lowercased() == "udid" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            if let udidValue = components?.queryItems?.first(where: { $0.name == "value" || $0.name == "udid" })?.value,
               !udidValue.isEmpty {
                settings.udid = udidValue
            }
        }
    }

    static func remindBeforeExpiry(_ app: SignedApp) {
        guard let validUntil = app.validUntil else { return }
        let triggerDate = validUntil.addingTimeInterval(-24 * 3600)
        let delay = triggerDate.timeIntervalSinceNow
        guard delay > 60 else { return }

        let content = UNMutableNotificationContent()
        content.title = "\(app.name) Expires Tomorrow"
        content.body = "Open KlyxSign to refresh \(app.name) before its 7-day provisioning profile expires."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
        let request = UNNotificationRequest(
            identifier: "klyx.expiry.\(app.id.uuidString)",
            content: content,
            trigger: trigger
        )
        UNUserNotificationCenter.current().add(request)
    }
}
