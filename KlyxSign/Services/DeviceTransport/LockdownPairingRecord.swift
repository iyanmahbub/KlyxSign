//
//  LockdownPairingRecord.swift
//  KlyxSign/Services/DeviceTransport
//
//  Clean-room parser, validator, and TLS material builder for Apple Lockdown
//  and RemotePairing (RPPairing) property-list records on iOS 16.0+.
//

import CryptoKit
import Foundation
import Network
import Security

enum KlyxDeviceTransportError: LocalizedError, Equatable {
    case simulatorUnavailable
    case missingArgument
    case cancelled
    case missingPairingRecord
    case invalidPairingRecord(String)
    case tlsIdentityFailure(String)
    case connectionFailed(String)
    case protocolError(String)
    case afcFailed(String)
    case installationFailed(String)

    var errorDescription: String? {
        switch self {
        case .simulatorUnavailable:
            return "Pairing is unavailable in the iOS Simulator."
        case .missingArgument:
            return "missing argument"
        case .cancelled:
            return "The device operation was cancelled."
        case .missingPairingRecord:
            return "No pairing record is stored on this device."
        case .invalidPairingRecord(let detail):
            return "Invalid pairing record: \(detail)"
        case .tlsIdentityFailure(let detail):
            return "Could not configure pairing TLS credentials: \(detail)"
        case .connectionFailed(let detail):
            return "Device tunnel connection failed: \(detail)"
        case .protocolError(let detail):
            return "Device lockdown protocol error: \(detail)"
        case .afcFailed(let detail):
            return "AFC package staging failed: \(detail)"
        case .installationFailed(let detail):
            return "Application installation failed: \(detail)"
        }
    }
}

struct LockdownPairingRecord: Sendable {
    enum Kind: Sendable, Equatable {
        case lockdown
        case remotePairing
    }

    var kind: Kind
    var hostID: String
    var systemBUID: String
    var hostCertificatePEM: Data
    var hostPrivateKeyPEM: Data
    var deviceCertificatePEM: Data
    var rootCertificatePEM: Data
    var rawPlistData: Data

    static var defaultPairingFileURL: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return docs
            .appendingPathComponent("KlyxSign", isDirectory: true)
            .appendingPathComponent("pairing_record.plist")
    }

    static var isTunnelSupportedInBuild: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
    }

    static func hasRecord(at url: URL = defaultPairingFileURL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func load(from url: URL = defaultPairingFileURL) throws -> LockdownPairingRecord {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw KlyxDeviceTransportError.missingPairingRecord
        }
        let data = try Data(contentsOf: url)
        return try parse(data)
    }

    static func importRecord(_ data: Data, to url: URL = defaultPairingFileURL) throws {
        let parsed = try parse(data)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try parsed.rawPlistData.write(to: url, options: [.atomic, .completeFileProtection])
    }

    static func parse(_ data: Data) throws -> LockdownPairingRecord {
        guard !data.isEmpty, data.count <= 256 * 1024 else {
            throw KlyxDeviceTransportError.invalidPairingRecord("File is empty or exceeds size bounds.")
        }
        let rawObject: Any
        do {
            rawObject = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        } catch {
            throw KlyxDeviceTransportError.invalidPairingRecord("Not a valid XML or binary property list.")
        }
        guard let dict = rawObject as? [String: Any] else {
            throw KlyxDeviceTransportError.invalidPairingRecord("Root object must be a dictionary.")
        }

        if let hostID = dict["HostID"] as? String,
           let hostCert = extractDataField(dict["HostCertificate"]),
           let hostKey = extractDataField(dict["HostPrivateKey"]),
           let deviceCert = extractDataField(dict["DeviceCertificate"]) {
            let systemBUID = (dict["SystemBUID"] as? String) ?? UUID().uuidString.uppercased()
            let rootCert = extractDataField(dict["RootCertificate"]) ?? hostCert
            guard !hostID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw KlyxDeviceTransportError.invalidPairingRecord("HostID cannot be empty.")
            }
            return LockdownPairingRecord(
                kind: .lockdown,
                hostID: hostID,
                systemBUID: systemBUID,
                hostCertificatePEM: hostCert,
                hostPrivateKeyPEM: hostKey,
                deviceCertificatePEM: deviceCert,
                rootCertificatePEM: rootCert,
                rawPlistData: data
            )
        }

        if let identifier = (dict["identifier"] as? String) ?? (dict["HostID"] as? String),
           !identifier.isEmpty,
           dict["privateKey"] != nil || dict["remoteUnlockHostKey"] != nil || dict["altIRK"] != nil {
            let privKey = extractDataField(dict["privateKey"]) ?? Data()
            let peerPub = extractDataField(dict["peerPublicKey"]) ?? Data()
            return LockdownPairingRecord(
                kind: .remotePairing,
                hostID: identifier,
                systemBUID: (dict["SystemBUID"] as? String) ?? identifier,
                hostCertificatePEM: Data(),
                hostPrivateKeyPEM: privKey,
                deviceCertificatePEM: peerPub,
                rootCertificatePEM: Data(),
                rawPlistData: data
            )
        }

        throw KlyxDeviceTransportError.invalidPairingRecord(
            "Missing required Lockdown or RemotePairing credential keys."
        )
    }

    // MARK: - PEM / DER Material Extraction & TLS Pinning

    func makeTLSOptions() throws -> NWProtocolTLS.Options {
        let options = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(options.securityProtocolOptions, .TLSv12)

        let expectedDeviceDER = Self.pemToDER(deviceCertificatePEM)
        let expectedRootDER = Self.pemToDER(rootCertificatePEM)

        if let identity = try makeSecIdentityIfAvailable() {
            sec_protocol_options_set_local_identity(options.securityProtocolOptions, identity)
        }

        let verifyQueue = DispatchQueue(label: "com.klyxsign.lockdown.tls-verify")
        sec_protocol_options_set_verify_block(
            options.securityProtocolOptions,
            { _, trustRef, completion in
                let secTrust = sec_trust_copy_ref(trustRef).takeRetainedValue()
                guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate],
                      let leaf = chain.first else {
                    completion(false)
                    return
                }
                let leafDER = SecCertificateCopyData(leaf) as Data
                if !expectedDeviceDER.isEmpty && leafDER == expectedDeviceDER {
                    completion(true)
                    return
                }
                if !expectedRootDER.isEmpty && chain.contains(where: { (SecCertificateCopyData($0) as Data) == expectedRootDER }) {
                    completion(true)
                    return
                }
                completion(expectedDeviceDER.isEmpty && expectedRootDER.isEmpty)
            },
            verifyQueue
        )
        return options
    }

    private func makeSecIdentityIfAvailable() throws -> sec_identity_t? {
        let certDER = Self.pemToDER(hostCertificatePEM)
        let keyDER = Self.pemToDER(hostPrivateKeyPEM)
        guard !certDER.isEmpty, !keyDER.isEmpty else {
            return nil
        }
        guard let certificate = SecCertificateCreateWithData(nil, certDER as CFData) else {
            throw KlyxDeviceTransportError.tlsIdentityFailure("HostCertificate is not valid X.509 DER.")
        }
        guard let privateKey = Self.importPrivateKey(fromDER: keyDER) else {
            throw KlyxDeviceTransportError.tlsIdentityFailure("HostPrivateKey could not be decoded.")
        }

        let tag = "com.klyxsign.ephemeral.lockdown.\(UUID().uuidString)"
        let keyAddQuery: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecValueRef as String: privateKey,
            kSecAttrApplicationTag as String: Data(tag.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let certAddQuery: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: certificate,
            kSecAttrLabel as String: tag,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        _ = SecItemAdd(keyAddQuery as CFDictionary, nil)
        _ = SecItemAdd(certAddQuery as CFDictionary, nil)
        defer {
            SecItemDelete([
                kSecClass as String: kSecClassKey,
                kSecAttrApplicationTag as String: Data(tag.utf8)
            ] as CFDictionary)
            SecItemDelete([
                kSecClass as String: kSecClassCertificate,
                kSecAttrLabel as String: tag
            ] as CFDictionary)
        }

        var item: CFTypeRef?
        let identityQuery: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecReturnRef as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        let status = SecItemCopyMatching(identityQuery as CFDictionary, &item)
        if status == errSecSuccess, let unwrapped = item {
            // CoreFoundation bridging for SecIdentity
            let identityRef = unsafeBitCast(unwrapped, to: SecIdentity.self)
            return sec_identity_create(identityRef)
        }
        return nil
    }

    static func pemToDER(_ raw: Data) -> Data {
        guard !raw.isEmpty else { return Data() }
        guard let text = String(data: raw, encoding: .utf8),
              text.contains("-----BEGIN ") else {
            return raw
        }
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("-----") }
        let base64Joined = lines.joined()
        return Data(base64Encoded: base64Joined) ?? raw
    }

    private static func importPrivateKey(fromDER der: Data) -> SecKey? {
        let unwrappedRSA = stripPKCS8PrivateKeyWrapperIfPresent(der)
        let rsaAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        if let rsaKey = SecKeyCreateWithData(unwrappedRSA as CFData, rsaAttributes as CFDictionary, nil) {
            return rsaKey
        }
        let ecAttributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        return SecKeyCreateWithData(der as CFData, ecAttributes as CFDictionary, nil)
    }

    private static func stripPKCS8PrivateKeyWrapperIfPresent(_ der: Data) -> Data {
        // PKCS#8 PrivateKeyInfo SEQUENCE { INTEGER 0, AlgorithmIdentifier, OCTET STRING <pkcs1> }
        let bytes = [UInt8](der)
        guard bytes.count > 26, bytes[0] == 0x30 else { return der }
        let rsaOID: [UInt8] = [0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]
        guard let oidRange = der.range(of: Data(rsaOID)) else { return der }
        var cursor = oidRange.upperBound
        while cursor < bytes.count && bytes[cursor] != 0x04 {
            cursor += 1
        }
        guard cursor + 2 < bytes.count, bytes[cursor] == 0x04 else { return der }
        cursor += 1
        let lenByte = Int(bytes[cursor])
        cursor += 1
        let innerLength: Int
        if (lenByte & 0x80) == 0 {
            innerLength = lenByte
        } else {
            let countBytes = lenByte & 0x7F
            guard countBytes > 0, countBytes <= 4, cursor + countBytes <= bytes.count else { return der }
            var acc = 0
            for idx in 0..<countBytes {
                acc = (acc << 8) | Int(bytes[cursor + idx])
            }
            cursor += countBytes
            innerLength = acc
        }
        guard cursor + innerLength <= bytes.count else { return der }
        return Data(bytes[cursor..<(cursor + innerLength)])
    }

    private static func extractDataField(_ value: Any?) -> Data? {
        if let data = value as? Data, !data.isEmpty {
            return data
        }
        if let text = value as? String, !text.isEmpty {
            return Data(text.utf8)
        }
        return nil
    }
}
