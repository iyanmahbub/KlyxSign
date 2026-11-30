//
//  SignerDomainModels.swift
//  KlyxSign/Services/State
//
//  First-party domain value types, Keychain storage wrapper, filesystem paths,
//  and localization state for KlyxSign's signing, library, and catalog services.
//

import Foundation
import KlyxShared
import Security

struct SayoError: LocalizedError, Equatable, Sendable {
    let message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? {
        message
    }
}

enum SecondFactor: String, Codable, Sendable, Equatable, CaseIterable {
    case trustedDevice
    case sms
}

enum Paths {
    static var support: URL { KlyxPaths.support }
    static var certificates: URL { KlyxPaths.signerCertificates }
    static var library: URL { KlyxPaths.dir("Library") }
    static var signed: URL { KlyxPaths.signed }
    static var tweaks: URL { KlyxPaths.tweaks }
    static var stateFile: URL { KlyxPaths.signerStateFile }
}

enum Keychain {
    static let service = Klyx.bundleID
    private static let legacyService = "com.sayosign.app"

    static func set(_ value: String, for account: String) {
        setData(Data(value.utf8), for: account)
    }

    static func get(_ account: String) -> String? {
        guard let data = getData(account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ account: String) {
        for targetService in [service, legacyService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: targetService,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
    }

    static func setData(_ data: Data, for account: String) {
        delete(account)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    static func getData(_ account: String) -> Data? {
        if let current = copyData(account: account, inService: service) {
            return current
        }
        if let migrated = copyData(account: account, inService: legacyService) {
            setData(migrated, for: account)
            return migrated
        }
        return nil
    }

    private static func copyData(account: String, inService targetService: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: targetService,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            return nil
        }
        return data
    }
}

struct Identity {
    let certificate: Data
    let chain: [Data]
    let key: SecKey
}

enum OCSPStatus: String, Codable, Hashable, Sendable {
    case unchecked
    case good
    case revoked
    case unknown
}

struct CertDetails: Codable, Hashable, Sendable {
    var commonName: String
    var organization: String
    var team: String?
    var serial: String
    var notBefore: Date
    var notAfter: Date
}

struct ProfileDetails: Codable, Hashable, Sendable {
    var name: String
    var teamName: String
    var teamID: String
    var appID: String
    var uuid: String
    var expiration: Date
    var creation: Date?
    var devices: [String]
    var allDevices: Bool
    var getTaskAllow: Bool
    var entitlementKeys: [String]
    var localProvision: Bool

    var provisionsAllDevices: Bool {
        get { allDevices }
        set { allDevices = newValue }
    }

    init(name: String,
         teamName: String,
         teamID: String,
         appID: String,
         uuid: String = "",
         expiration: Date,
         devices: [String],
         provisionsAllDevices: Bool,
         localProvision: Bool = false) {
        self.name = name
        self.teamName = teamName
        self.teamID = teamID
        self.appID = appID
        self.uuid = uuid
        self.expiration = expiration
        self.creation = nil
        self.devices = devices
        self.allDevices = provisionsAllDevices
        self.getTaskAllow = false
        self.entitlementKeys = []
        self.localProvision = localProvision
    }

    init(name: String,
         teamName: String,
         teamID: String,
         appID: String,
         expiration: Date,
         creation: Date?,
         devices: [String],
         allDevices: Bool,
         getTaskAllow: Bool,
         entitlementKeys: [String],
         uuid: String = "",
         localProvision: Bool = false) {
        self.name = name
        self.teamName = teamName
        self.teamID = teamID
        self.appID = appID
        self.uuid = uuid
        self.expiration = expiration
        self.creation = creation
        self.devices = devices
        self.allDevices = allDevices
        self.getTaskAllow = getTaskAllow
        self.entitlementKeys = entitlementKeys
        self.localProvision = localProvision
    }
}

typealias ProfileInfo = ProfileDetails

struct StoredCertificate: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var nickname: String
    var added: Date
    var fromAppleID: Bool
    var appleEmail: String?
    var details: CertDetails
    var profile: ProfileInfo
    var ocsp: OCSPStatus = .unchecked
    var ocspChecked: Date?
    var revokedAt: Date?

    var expires: Date {
        min(details.notAfter, profile.expiration)
    }

    var isExpired: Bool {
        expires <= Date()
    }

    var daysLeft: Int {
        let remaining = expires.timeIntervalSinceNow
        guard remaining > 0 else { return 0 }
        return Int(ceil(remaining / 86_400.0))
    }
}

struct LibraryApp: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var name: String
    var bundleID: String
    var version: String
    var bundleFolderName: String
    var addedAt: Date
    var source: String = ""
}

struct SignedApp: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var libraryID: UUID?
    var name: String
    var bundleID: String
    var version: String
    var certificateName: String
    var signedAt: Date
    var ipaFile: String
    var size: Int64
    var tweaks: [String]
    var viaAppleID: Bool
    var certificateID: UUID?
    var localProvision: Bool
    var validUntil: Date?
    var container: Bool?
}

struct RepoApp: Identifiable, Codable, Hashable, Sendable {
    var id: String
    var sourceID: UUID
    var name: String
    var bundleID: String
    var developer: String
    var subtitle: String
    var description: String
    var iconURL: String
    var version: String
    var date: String
    var downloadURL: String
    var sha256: String?
    var size: Int64
    var tint: String?
    var screenshots: [String]

    init(id: String? = nil,
         sourceID: UUID,
         name: String,
         bundleID: String,
         developer: String = "",
         subtitle: String = "",
         description: String = "",
         iconURL: String = "",
         version: String = "",
         date: String = "",
         downloadURL: String,
         sha256: String? = nil,
         size: Int64 = 0,
         tint: String? = nil,
         screenshots: [String] = []) {
        self.id = id ?? "\(sourceID.uuidString):\(bundleID):\(version)"
        self.sourceID = sourceID
        self.name = name
        self.bundleID = bundleID
        self.developer = developer
        self.subtitle = subtitle
        self.description = description
        self.iconURL = iconURL
        self.version = version
        self.date = date
        self.downloadURL = downloadURL
        self.sha256 = sha256
        self.size = size
        self.tint = tint
        self.screenshots = screenshots
    }
}

struct RepoSource: Identifiable, Codable, Hashable, Sendable {
    var id: UUID
    var url: String
    var name: String
    var iconURL: String?
    var lastRefresh: Date?
    var apps: [RepoApp]

    init(id: UUID = UUID(),
         url: String,
         name: String,
         iconURL: String? = nil,
         lastRefresh: Date? = nil,
         apps: [RepoApp] = []) {
        self.id = id
        self.url = url
        self.name = name
        self.iconURL = iconURL
        self.lastRefresh = lastRefresh
        self.apps = apps
    }
}

struct SignerSettings: Codable, Equatable, Sendable {
    var selectedCertificate: UUID?
    var udid: String = ""
    var appearance: Int = 0
    var compressionLevel: Int = 6
    var anisetteURL: String = AnisettePreset.defaultURL
    var tunnelAddress: String = Klyx.pairingTunnelAddress
    var language: String = ""
}

@MainActor
final class LocalizationManager: ObservableObject {
    static let shared = LocalizationManager()

    @Published var locale: Locale = .current
    @Published var languageCode: String = ""

    func setLanguage(_ code: String) {
        languageCode = code
        if code.isEmpty {
            locale = .current
        } else {
            locale = Locale(identifier: code)
        }
    }
}
