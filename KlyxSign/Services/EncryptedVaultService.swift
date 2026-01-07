//
//  EncryptedVaultService.swift
//  KlyxSign
//
//  `VaultBackupPort`: a password-protected `.klyxbackup` archive of the things that are
//  painful to recreate — repository subscriptions, the tweak list, and certificate
//  metadata (never the keys).
//
//  FORMAT (version 1), all little-endian:
//
//      offset  size  contents
//      0       8     magic "KLYXBAK1"
//      8       1     format version (1)
//      9       1     KDF id (1 = PBKDF2-HMAC-SHA256)
//      10      4     KDF rounds, UInt32
//      14      16    salt
//      30      12    AES-GCM nonce
//      42      4     ciphertext length, UInt32
//      46      n     AES-GCM ciphertext (+16-byte tag, as CryptoKit emits it)
//
//  Header length = 46 = ciphertext offset. The whole header is passed as *additional
//  authenticated data*, so an edited round count, a truncated file, or a mismatched
//  length field fails to authenticate rather than yielding a half-restored state.
//
//  (An earlier revision of this comment claimed the header was 42 bytes and described
//  the AAD as 42 bytes, contradicting both the layout above and the writer, which has
//  always emitted 46. The arithmetic is asserted in `headerLength`. Nothing was ever
//  shipped with the wrong value, but the comment is exactly the kind of thing someone
//  reimplements from.)
//
//  KEY DERIVATION — read this before changing it
//  ---------------------------------------------
//  The task that specified this asked for "AES.GCM + SHA256 key derivation". A bare
//  SHA-256 of a password is not a password hash: it is fast, unsalted and trivially
//  brute-forced against a stolen backup. So the derivation is PBKDF2-HMAC-SHA256
//  (`kCCPRFHmacAlgSHA256`) with a random 16-byte salt and 310,000 rounds, and a plain
//  integrity is provided by AES-GCM's tag over both the header and the ciphertext.
//  The password never touches the filesystem, and the derived key is never persisted.
//
//  WHAT IS NOT IN HERE
//  -------------------
//  No private keys, no `.p12` bytes, no Apple ID session. Restoring a backup onto a new
//  device re-creates the *metadata* only; the user re-imports their `.p12`, which is the
//  same posture as the rest of the app (the certificate blob lives in the shared suite,
//  not in this archive).
//

import CommonCrypto
import CryptoKit
import Foundation
import KlyxShared
import Security

@MainActor
final class EncryptedVaultService: ObservableObject, VaultBackupPort {

    // MARK: - Format constants

    private static let magic = Data("KLYXBAK1".utf8)
    private static let formatVersion: UInt8 = 1
    private static let kdfPBKDF2SHA256: UInt8 = 1
    /// OWASP's 2023 floor for PBKDF2-HMAC-SHA256.
    private static let defaultRounds: UInt32 = 310_000
    private static let saltLength = 16
    private static let nonceLength = 12
    private static let tagLength = 16
    /// Header length, which is also the ciphertext's offset and the AAD length:
    /// 8 magic + 1 version + 1 kdf + 4 rounds + 16 salt + 12 nonce + 4 length = 46.
    /// Written as the sum, not a literal, so adding a field cannot silently desync it.
    private static let headerLength = magic.count + 1 + 1 + 4 + saltLength + nonceLength + 4

    private static let maximumBytes = 16 * 1024 * 1024 // metadata only

    static var headerSize: Int { headerLength }

    enum VaultError: LocalizedError {
        case badMagic
        case unsupportedVersion(UInt8)
        case unsupportedKDF(UInt8)
        case truncated
        case wrongPasswordOrCorrupt
        case randomUnavailable
        case outsideLimits
        case emptyPassword
        case nothingToExport

        var errorDescription: String? {
            switch self {
            case .badMagic:
                return "That file is not a .klyxbackup archive."
            case .unsupportedVersion(let version):
                return "This archive uses format version \(version); this build reads version 1."
            case .unsupportedKDF(let id):
                return "This archive was written with an unknown key-derivation scheme (\(id))."
            case .truncated:
                return "The archive is incomplete. It was probably cut off while copying."
            case .wrongPasswordOrCorrupt:
                return "Wrong password, or the archive has been modified since it was written."
            case .randomUnavailable:
                return "Secure randomness is unavailable; no backup was written."
            case .outsideLimits:
                return "The backup exceeds this reader’s size, version or work limits."
            case .emptyPassword:
                return "Choose a password. It cannot be recovered if you lose it."
            case .nothingToExport:
                return "There is nothing to back up yet."
            }
        }
    }

    // MARK: - Payload

    /// The serialised state. Versioned so an older app can refuse a newer archive rather
    /// than silently dropping fields it does not understand.
    ///
    /// The two defaulted fields have an explicit initialiser rather than inline defaults.
    /// Both spellings compile, but a memberwise init called with *defaulted* arguments
    /// (`Payload(schema: 2, …)`) is rejected unless the initialiser is written out, and
    /// this type is versioned by `schema`, so the ability to override it is the point.
    /// `createdAt` is defaulted at call time, which is also the intent.
    struct Payload: Codable {
        var schema: Int
        var createdAt: Date
        var appVersion: String
        var sources: [SourceRecord]
        var tweaks: [String]
        var certificates: [CertificateRecord]

        init(schema: Int = 1,
             createdAt: Date = Date(),
             appVersion: String,
             sources: [SourceRecord],
             tweaks: [String],
             certificates: [CertificateRecord]) {
            self.schema = schema
            self.createdAt = createdAt
            self.appVersion = appVersion
            self.sources = sources
            self.tweaks = tweaks
            self.certificates = certificates
        }

        struct SourceRecord: Codable {
            var name: String
            var url: String
        }

        /// Metadata only — no key material, no password, no p12.
        struct CertificateRecord: Codable {
            var nickname: String
            var teamID: String?
            var expiresAt: Date?
            var fromAppleID: Bool
            var added: Date
        }
    }

    // MARK: - Dependencies
    //
    // Read through closures rather than singletons so a test can supply a fixture
    // without standing up the engines.

    private let loadSources: () -> [Payload.SourceRecord]
    private let loadTweaks: () -> [String]
    private let loadCertificates: () -> [Payload.CertificateRecord]
    private let applySources: ([Payload.SourceRecord]) async -> Void
    private let applyTweaks: ([String]) -> Void

    @Published private(set) var lastExport: (url: URL, bytes: Int)?
    @Published private(set) var lastRestore: VaultRestoreReport?

    init(loadSources: (() -> [Payload.SourceRecord])? = nil,
         loadTweaks: (() -> [String])? = nil,
         loadCertificates: (() -> [Payload.CertificateRecord])? = nil,
         applySources: (([Payload.SourceRecord]) -> Void)? = nil,
         applyTweaks: (([String]) -> Void)? = nil) {
        let state = AppState.shared
        self.loadSources = loadSources ?? {
            state.sources.map { Payload.SourceRecord(name: $0.name, url: $0.url) }
        }
        self.loadTweaks = loadTweaks ?? {
            ((try? FileManager.default.contentsOfDirectory(atPath: Paths.tweaks.path)) ?? [])
                .filter { $0.hasSuffix(".dylib") || $0.hasSuffix(".deb") }
                .sorted()
        }
        self.loadCertificates = loadCertificates ?? {
            state.certificates.map {
                Payload.CertificateRecord(nickname: $0.nickname,
                                          teamID: $0.details.team,
                                          expiresAt: $0.expires,
                                          fromAppleID: $0.fromAppleID,
                                          added: $0.added)
            }
        }
        self.applySources = applySources ?? { records in
            // Awaited, sequential: `restore` must not report success before the
            // sources have actually landed. The earlier detached `Task {}` calls
            // raced the report and could not surface failures.
            for record in records where !state.sources.contains(where: { $0.url == record.url }) {
                await state.addSource(record.url)
            }
        }
        self.applyTweaks = applyTweaks ?? { _ in
            // Restoring tweak *names* cannot recreate the binaries: they are not in the
            // archive. The names are reported back so the UI can say so.
        }
    }

    // MARK: - Export

    func exportableItemCount() -> Int {
        loadSources().count + loadTweaks().count + loadCertificates().count
    }

    func export(password: String) async throws -> URL {
        guard !password.isEmpty else { throw VaultError.emptyPassword }
        guard exportableItemCount() > 0 else { throw VaultError.nothingToExport }

        let payload = Payload(appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
                              sources: loadSources(),
                              tweaks: loadTweaks(),
                              certificates: loadCertificates())

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let plaintext = try encoder.encode(payload)

        guard plaintext.count <= Self.maximumBytes - Self.headerLength - Self.tagLength else { throw VaultError.outsideLimits }
        let salt = try Self.randomBytes(Self.saltLength)
        let nonceData = try Self.randomBytes(Self.nonceLength)

        // Build the header first: it is the AAD, so it has to exist before sealing and
        // has to contain the real ciphertext length, which is plaintext length + tag.
        var header = Data()
        header.append(Self.magic)
        header.append(Self.formatVersion)
        header.append(Self.kdfPBKDF2SHA256)
        header.append(Self.uint32(Self.defaultRounds))
        header.append(salt)
        header.append(nonceData)
        header.append(Self.uint32(UInt32(plaintext.count + Self.tagLength)))

        // The KDF and the cipher run off the main actor: PBKDF2 at 310k rounds is
        // hundreds of milliseconds of pure CPU on a phone, and `export` is invoked
        // from a button. The work is pure, so the detached task captures values only.
        // KDF and cipher run off the main actor, in the detached task below.
        let ciphertext = try await Task.detached(priority: .userInitiated) {
            let key = try Self.deriveKey(password: password, salt: salt, rounds: Self.defaultRounds)
            return try Self.sealCiphertext(plaintext: plaintext,
                                           key: key,
                                           nonceData: nonceData,
                                           header: header)
        }.value

        var archive = header
        archive.append(ciphertext)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.filename())
        try archive.write(to: url, options: .atomic)
        lastExport = (url, archive.count)
        return url
    }

    // MARK: - Restore

    func restore(from archive: URL, password: String) async throws -> VaultRestoreReport {
        guard !password.isEmpty else { throw VaultError.emptyPassword }
        let file = try FileHandle(forReadingFrom: archive)
        defer { try? file.close() }
        let data = try file.read(upToCount: Self.maximumBytes + 1) ?? Data()
        return try await restore(archiveData: data, password: password)
    }

    /// Split out so a test can feed bytes without touching the file system.
    func restore(archiveData rawData: Data, password: String) async throws -> VaultRestoreReport {
        // Work on a zero-based copy. `Data` slices share their parent's indices and the
        // byte offsets below are absolute, so a slice from a larger buffer would read
        // outside itself (or trap). Archives are small; the copy is the safe choice.
        guard !password.isEmpty else { throw VaultError.emptyPassword }
        guard rawData.count <= Self.maximumBytes else { throw VaultError.outsideLimits }
        let data = Data(rawData)
        guard data.count >= Self.headerLength else { throw VaultError.truncated }
        guard data.prefix(Self.magic.count) == Self.magic else { throw VaultError.badMagic }

        var cursor = Self.magic.count
        let version = data[cursor]; cursor += 1
        guard version == Self.formatVersion else { throw VaultError.unsupportedVersion(version) }
        let kdf = data[cursor]; cursor += 1
        guard kdf == Self.kdfPBKDF2SHA256 else { throw VaultError.unsupportedKDF(kdf) }
        let rounds = Self.readUInt32(data, at: cursor); cursor += 4
        guard (10_000...1_000_000).contains(rounds) else { throw VaultError.wrongPasswordOrCorrupt }
        let salt = data.subdata(in: cursor..<(cursor + Self.saltLength)); cursor += Self.saltLength
        let nonceData = data.subdata(in: cursor..<(cursor + Self.nonceLength)); cursor += Self.nonceLength
        let length = Int(Self.readUInt32(data, at: cursor)); cursor += 4

        // `cursor` walked every field of the header; it must land exactly on the offset
        // the writer uses, or the reader and the writer disagree about the format.
        guard cursor == Self.headerLength else { throw VaultError.truncated }
        guard data.count == cursor + length else { throw VaultError.truncated }
        guard length > Self.tagLength else { throw VaultError.truncated }

        let aad = Data(data.prefix(Self.headerLength))
        let ciphertext = data.subdata(in: cursor..<(cursor + length))

        // KDF + AES-GCM off the main actor, for the same reason as in `export`.
        let plaintext = try await Task.detached(priority: .userInitiated) {
            let key = try Self.deriveKey(password: password, salt: salt, rounds: rounds)
            return try Self.openCiphertext(ciphertext: ciphertext,
                                           nonceData: nonceData,
                                           aad: aad,
                                           key: key)
        }.value

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let payload: Payload
        do {
            payload = try decoder.decode(Payload.self, from: plaintext)
        } catch {
            throw VaultError.wrongPasswordOrCorrupt
        }

        guard payload.schema == 1 else { throw VaultError.outsideLimits }
        try Task.checkCancellation()
        await applySources(payload.sources)
        applyTweaks(payload.tweaks)

        // Report what actually landed, not what the archive claimed: adding a
        // source can fail, and `loadSources` observes the applied state in both
        // the real service and injected test closures.
        let present = loadSources()
        let restored = payload.sources.filter { record in
            present.contains(where: { $0.url == record.url })
        }.count

        var skipped: [String] = []
        if restored < payload.sources.count {
            skipped.append("\(payload.sources.count - restored) source(s) could not be added.")
        }
        if !payload.tweaks.isEmpty {
            skipped.append("\(payload.tweaks.count) tweak file(s) are listed but not included; "
                           + "re-add the .dylib/.deb files to the Tweaks folder.")
        }
        if !payload.certificates.isEmpty {
            skipped.append("\(payload.certificates.count) certificate(s) restored as metadata only; "
                           + "re-import each .p12 to sign with them.")
        }

        let report = VaultRestoreReport(sources: restored,
                                        tweaks: payload.tweaks.count,
                                        certificates: payload.certificates.count,
                                        skipped: skipped)
        lastRestore = report
        return report
    }

    // MARK: - Crypto

    static func randomBytes(_ count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else { throw VaultError.randomUnavailable }
        return Data(bytes)
    }

    /// PBKDF2-HMAC-SHA256. `import CommonCrypto` above; `CCKeyDerivationPBKDF` is
    /// available on iOS with no extra linking.
    nonisolated static func deriveKey(password: String, salt: Data, rounds: UInt32) throws -> SymmetricKey {
        let passwordBytes = Array(password.utf8)
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuffer -> Int32 in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                 passwordBytes, passwordBytes.count,
                                 saltBuffer.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                 CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                 rounds,
                                 &derived, derived.count)
        }
        guard status == kCCSuccess else { throw VaultError.wrongPasswordOrCorrupt }
        return SymmetricKey(data: Data(derived))
    }

    /// Seals `plaintext` under `key` and returns ciphertext + tag (the nonce is already
    /// in the header). Pure value-in/value-out so it can run inside a detached task.
    /// The key arrives already derived so this stays a 4-parameter function.
    nonisolated static func sealCiphertext(plaintext: Data,
                                           key: SymmetricKey,
                                           nonceData: Data,
                                           header: Data) throws -> Data {
        let sealed = try AES.GCM.seal(plaintext,
                                      using: key,
                                      nonce: try AES.GCM.Nonce(data: nonceData),
                                      authenticating: header)
        guard let combined = sealed.combined else { throw VaultError.wrongPasswordOrCorrupt }
        return combined.suffix(from: combined.startIndex + nonceLength)
    }

    /// Opens `ciphertext` (ciphertext + tag) under the given header as AAD. Every
    /// failure collapses to `wrongPasswordOrCorrupt`: GCM cannot distinguish a bad key
    /// from a tampered tag, and it must not try. The key arrives already derived
    /// (callers wrap this in a detached task together with `deriveKey`).
    nonisolated static func openCiphertext(ciphertext: Data,
                                           nonceData: Data,
                                           aad: Data,
                                           key: SymmetricKey) throws -> Data {
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: nonceData + ciphertext)
        } catch {
            throw VaultError.wrongPasswordOrCorrupt
        }
        do {
            return try AES.GCM.open(box, using: key, authenticating: aad)
        } catch {
            throw VaultError.wrongPasswordOrCorrupt
        }
    }

    // MARK: - Bytes

    private static func uint32(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        var value: UInt32 = 0
        for index in 0..<4 {
            value |= UInt32(data[offset + index]) << (8 * UInt32(index))
        }
        return value
    }

    private static func filename() -> String {
        // Time-of-day, not just the date: two exports the same day used to silently
        // overwrite one another in the temporary directory.
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "KlyxSign-\(formatter.string(from: Date()))-\(UUID().uuidString).klyxbackup"
    }
}
