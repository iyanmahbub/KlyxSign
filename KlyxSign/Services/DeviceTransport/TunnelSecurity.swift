//
//  TunnelSecurity.swift
//  KlyxSign
//
//  The trust model of the pairing tunnel, in one place.
//
//  Pairing gives us exactly one thing to hold on to: the certificate the phone
//  presented when it paired. Everything else — the tunnel address, the service
//  port, the session ID — is ephemeral. So the security policy here is short:
//
//    * The peer must present the leaf certificate we stored. Not "a certificate
//      that chains to something the system trusts" — pairing certificates are
//      device-local and self-signed, so chain validation is not evidence. The
//      comparison is made through SHA-256 fingerprints, then confirmed byte for
//      byte, so a mismatch cannot leak how much of the DER agreed.
//    * We present our own host identity (certificate + private key from the
//      Keychain) when we have one, because that is what makes the phone accept a
//      session at all.
//    * A peer we hold no record for is allowed exactly once: a first-contact
//      probe, where the system trust evaluation stands in and we report what it
//      said rather than pretending we pinned something.
//
//  This file holds the value types that policy is written against. The policy
//  itself is enforced by `TunnelConnection`'s verification block, which is the
//  only place that gets to call the TLS completion handler.
//

import CryptoKit
import Foundation
import KlyxShared

// MARK: - Device certificate

/// The device's leaf certificate, pinned at pairing time.
struct DeviceCertificate {
    let der: Data
    let sha256Hex: String

    init(der: Data) {
        self.der = der
        self.sha256Hex = Self.fingerprint(of: der)
    }

    init?(secCertificate: SecCertificate) {
        let data = SecCertificateCopyData(secCertificate) as Data
        guard !data.isEmpty else { return nil }
        self.init(der: data)
    }

    var secCertificate: SecCertificate? {
        SecCertificateCreateWithData(nil, der as CFData)
    }

    var isEmpty: Bool { der.isEmpty }

    func matches(_ other: DeviceCertificate) -> Bool {
        guard sha256Hex == other.sha256Hex else { return false }
        return der == other.der
    }

    static func fingerprint(of der: Data) -> String {
        SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    /// First eight hex bytes: enough to recognise a certificate in a log, not
    /// enough to be useful to anyone reading one.
    var shortFingerprint: String { String(sha256Hex.prefix(16)) }
}

// MARK: - Endpoint

/// A tunnel address. `host` is normally LocalDevVPN's captured gateway and `port`
/// is the device-side service port.
struct TunnelEndpoint: Hashable, Sendable {
    var host: String
    var port: UInt16

    /// The documented LocalDevVPN pairing endpoint (10.7.0.1:49152).
    static let localDevVPN = TunnelEndpoint(host: Klyx.pairingTunnelAddress,
                                            port: Klyx.pairingTunnelPort)

    init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// Re-targets the same tunnel address at a service port the device handed out.
    func service(_ port: UInt16) -> TunnelEndpoint {
        TunnelEndpoint(host: host, port: port)
    }

    var isValid: Bool {
        !host.trimmingCharacters(in: .whitespaces).isEmpty && port > 0
    }

    var description: String { "\(host):\(port)" }
}

// MARK: - Errors

enum TunnelError: LocalizedError, Equatable {
    case invalidEndpoint(String)
    case timedOut(String)
    case connectionFailed(String)
    case connectionClosed
    case cancelled
    case tlsFailed(String)
    case peerCertificateMismatch(expected: String, actual: String)
    case peerUntrusted(String)
    case missingIdentity(String)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint(let endpoint):
            return "The pairing tunnel endpoint \(endpoint) is not usable."
        case .timedOut(let operation):
            return "The pairing tunnel timed out while \(operation). "
                + "Check that LocalDevVPN is connected."
        case .connectionFailed(let reason):
            return "The pairing tunnel connection failed: \(reason)"
        case .connectionClosed:
            return "The pairing tunnel closed the connection before the exchange finished."
        case .cancelled:
            return "The pairing tunnel operation was cancelled."
        case .tlsFailed(let reason):
            return "The pairing tunnel refused the TLS session: \(reason)"
        case .peerCertificateMismatch(let expected, let actual):
            return "The tunnel peer presented a different certificate "
                + "(expected \(expected), received \(actual))."
        case .peerUntrusted(let reason):
            return "The tunnel peer certificate could not be verified: \(reason)"
        case .missingIdentity(let reason):
            return "The pairing record has no usable host identity: \(reason)"
        }
    }
}

// MARK: - TLS identity

/// The host half of a pairing: our certificate plus the private key that proves
/// we own it. Presented to the device during the TLS handshake, which is what
/// turns "some process on this phone" into "the host this phone paired with".
struct TunnelTLSIdentity {
    let certificateDER: Data
    let privateKey: SecKey

    init?(certificateDER: Data, privateKey: SecKey) {
        guard !certificateDER.isEmpty,
              SecCertificateCreateWithData(nil, certificateDER as CFData) != nil else { return nil }
        self.certificateDER = certificateDER
        self.privateKey = privateKey
    }

    var secIdentity: sec_identity_t? {
        guard let certificate = SecCertificateCreateWithData(nil, certificateDER as CFData) else {
            return nil
        }
        return sec_identity_create(certificate, privateKey)
    }
}

/// How to secure a connection. A pairing record that predates this transport may
/// carry no host certificate and no stored peer, so both halves are optional —
/// optional *explicitly*, never by silently skipping verification.
struct TunnelTLSConfiguration {
    var localIdentity: TunnelTLSIdentity?
    /// The leaf certificate the peer must present. Nil only for a first-contact
    /// probe, where the system trust chain is evaluated instead.
    var expectedPeer: DeviceCertificate?
    var serverName: String?

    init(localIdentity: TunnelTLSIdentity? = nil,
         expectedPeer: DeviceCertificate? = nil,
         serverName: String? = nil) {
        self.localIdentity = localIdentity
        self.expectedPeer = expectedPeer
        self.serverName = serverName
    }

    /// TLS 1.2 is the oldest version lockdown services accept; pinning the floor
    /// keeps a downgraded handshake from being silently acceptable.
    static let minimumTLSVersion = tls_protocol_version_t.TLSv12
}
