//
//  AppleCSRBuilder.swift
//  KlyxSign/Services/AppleID
//
//  Clean-room RSA-2048 keypair generator and RFC 2986 (PKCS#10) DER/PEM
//  Certificate Signing Request builder using Apple `Security.framework`.
//

import Foundation
import Security

enum AppleCSRBuilder {

    static func generateRSA2048PrivateKey() throws -> (privateKey: SecKey, externalPKCS1: Data) {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeySizeInBits as String: 2048
        ]
        var error: Unmanaged<CFError>?
        guard let privateKey = SecKeyCreateRandomKey(attributes as CFDictionary, &error) else {
            let detail = error?.takeRetainedValue().localizedDescription ?? "SecKeyCreateRandomKey failed"
            throw KlyxSignError("Could not generate 2048-bit RSA key: \(detail)")
        }
        guard let external = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
            let detail = error?.takeRetainedValue().localizedDescription ?? "SecKeyCopyExternalRepresentation failed"
            throw KlyxSignError("Could not export RSA private key bytes: \(detail)")
        }
        return (privateKey, external)
    }

    static func restoreRSAPrivateKey(from externalPKCS1: Data) throws -> SecKey {
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
            kSecAttrKeySizeInBits as String: 2048
        ]
        var error: Unmanaged<CFError>?
        guard let restored = SecKeyCreateWithData(externalPKCS1 as CFData, attributes as CFDictionary, &error) else {
            let detail = error?.takeRetainedValue().localizedDescription ?? "SecKeyCreateWithData failed"
            throw KlyxSignError("Could not restore Apple ID RSA private key: \(detail)")
        }
        return restored
    }

    static func buildPEMSigningRequest(privateKey: SecKey, commonName: String, email: String) throws -> String {
        guard let publicKey = SecKeyCopyPublicKey(privateKey) else {
            throw KlyxSignError("Could not derive RSA public key for CSR.")
        }
        var keyError: Unmanaged<CFError>?
        guard let rsaPubPKCS1 = SecKeyCopyExternalRepresentation(publicKey, &keyError) as Data? else {
            throw KlyxSignError("Could not export RSA public key for CSR.")
        }

        // SubjectPublicKeyInfo = SEQUENCE { rsaEncryption OID + NULL, BIT STRING(0x00 || rsaPubPKCS1) }
        let rsaEncryptionOID = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00])
        let algSeq = derSequence(rsaEncryptionOID)
        let spki = derSequence(algSeq + derBitString(rsaPubPKCS1))

        // Name = SEQUENCE { RDN(emailAddress), RDN(CN), RDN(C=US) }
        let oidEmail = Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x01])
        let oidCN = Data([0x06, 0x03, 0x55, 0x04, 0x03])
        let oidCountry = Data([0x06, 0x03, 0x55, 0x04, 0x06])

        let rdnEmail = derSet(derSequence(oidEmail + derIA5String(email)))
        let rdnCN = derSet(derSequence(oidCN + derUTF8String(commonName)))
        let rdnCountry = derSet(derSequence(oidCountry + derPrintableString("US")))
        let subject = derSequence(rdnEmail + rdnCN + rdnCountry)

        // CertificationRequestInfo ::= SEQUENCE { version INTEGER(0), subject, subjectPKInfo, attributes [0] IMPLICIT }
        let versionZero = Data([0x02, 0x01, 0x00])
        let emptyAttrs = Data([0xA0, 0x00])
        let certReqInfo = derSequence(versionZero + subject + spki + emptyAttrs)

        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(
            privateKey,
            .rsaSignatureMessagePKCS1v15SHA256,
            certReqInfo as CFData,
            &signError
        ) as Data? else {
            let detail = signError?.takeRetainedValue().localizedDescription ?? "signature failed"
            throw KlyxSignError("Failed signing PKCS#10 CSR: \(detail)")
        }

        // sha256WithRSAEncryption = 1.2.840.113549.1.1.11
        let sha256RSA = derSequence(
            Data([0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x0B, 0x05, 0x00])
        )
        let csrDER = derSequence(certReqInfo + sha256RSA + derBitString(signature))
        let base64 = csrDER.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN CERTIFICATE REQUEST-----\n\(base64)\n-----END CERTIFICATE REQUEST-----\n"
    }

    // MARK: - Minimal DER Encoders

    private static func derLength(_ length: Int) -> Data {
        if length < 0x80 {
            return Data([UInt8(length)])
        }
        var value = length
        var octets: [UInt8] = []
        while value > 0 {
            octets.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return Data([0x80 | UInt8(octets.count)] + octets)
    }

    private static func derTLV(tag: UInt8, body: Data) -> Data {
        Data([tag]) + derLength(body.count) + body
    }

    private static func derSequence(_ body: Data) -> Data {
        derTLV(tag: 0x30, body: body)
    }

    private static func derSet(_ body: Data) -> Data {
        derTLV(tag: 0x31, body: body)
    }

    private static func derBitString(_ bits: Data) -> Data {
        derTLV(tag: 0x03, body: Data([0x00]) + bits)
    }

    private static func derUTF8String(_ text: String) -> Data {
        derTLV(tag: 0x0C, body: Data(text.utf8))
    }

    private static func derPrintableString(_ text: String) -> Data {
        derTLV(tag: 0x13, body: Data(text.utf8))
    }

    private static func derIA5String(_ text: String) -> Data {
        derTLV(tag: 0x16, body: Data(text.utf8))
    }
}
