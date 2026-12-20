//
//  GroupCrypto.swift
//  Project iRockgel
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// The cryptography of group sync, exactly as the sync protocol defines it
/// (docs/sync-protocol.md in the server repository, "Cryptography"; SRS
/// R11.6, R11.12). Both apps must produce the same bytes, so nothing here
/// may change without changing the protocol. The Android app's version is
/// `GroupCrypto.kt`.
///
/// AES-256-GCM, HKDF-SHA256, ECDSA and ECDH on P-256, and SHA-256, all from
/// CryptoKit. Public keys are X.509 SubjectPublicKeyInfo DER, private keys
/// PKCS#8 DER, and signatures DER, as on Android.
nonisolated enum GroupCrypto {
    /// The first byte of every encrypted value: the format version.
    static let format: UInt8 = 0x01

    private static let nonceLength = 12
    private static let tagLength = 16

    /// Data from another phone that doesn't follow the protocol, or doesn't
    /// decrypt or verify.
    enum ProtocolError: Error, Equatable {
        case malformed
        case doesNotDecrypt
        /// A format version this app doesn't know: the other phone has a newer app.
        case unknownFormat
    }

    static func randomBytes(_ count: Int) -> Data {
        BackupCrypto.randomBytes(count)
    }

    static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }

    static func hmac(key: Data, data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// HKDF-SHA256 (RFC 5869). An empty salt means 32 zero bytes.
    static func hkdf(ikm: Data, salt: Data, info: Data, length: Int = 32) -> Data {
        let prk = hmac(key: salt.isEmpty ? Data(count: 32) : salt, data: ikm)
        var output = Data()
        var previous = Data()
        var counter: UInt8 = 1
        while output.count < length {
            previous = hmac(key: prk, data: previous + info + Data([counter]))
            output.append(previous.prefix(length - output.count))
            counter += 1
        }
        return output
    }

    /// `HKDF(k, "label")` in the protocol: 32 zero bytes of salt, the UTF-8
    /// label as info, 32 bytes out.
    static func derive(_ key: Data, _ label: String) -> Data {
        hkdf(ikm: key, salt: Data(count: 32), info: Data(label.utf8))
    }

    // MARK: Signatures (ECDSA P-256, SHA-256)

    /// A new signing key pair: the private key as PKCS#8, the public as X.509.
    static func newSigningKey() -> (privateKey: Data, publicKey: Data) {
        let key = P256.Signing.PrivateKey()
        return (key.derRepresentation, key.publicKey.derRepresentation)
    }

    static func sign(privateKey: Data, _ data: Data) throws -> Data {
        guard let key = try? P256.Signing.PrivateKey(derRepresentation: privateKey) else {
            throw ProtocolError.malformed
        }
        return try key.signature(for: data).derRepresentation
    }

    /// False for a bad signature or a key that can't be read.
    static func verify(publicKey: Data, _ data: Data, signature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(derRepresentation: publicKey),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(parsed, for: data)
    }

    // MARK: Key agreement (ECDH P-256)

    /// A new agreement key pair: the private key as PKCS#8, the public as X.509.
    static func newAgreementKey() -> (privateKey: Data, publicKey: Data) {
        let key = P256.KeyAgreement.PrivateKey()
        return (key.derRepresentation, key.publicKey.derRepresentation)
    }

    /// The shared secret: the x coordinate, as javax.crypto gives it.
    static func ecdh(privateKey: Data, theirPublicKey: Data) throws -> Data {
        guard let mine = try? P256.KeyAgreement.PrivateKey(derRepresentation: privateKey),
              let theirs = try? P256.KeyAgreement.PublicKey(derRepresentation: theirPublicKey),
              let shared = try? mine.sharedSecretFromKeyAgreement(with: theirs)
        else { throw ProtocolError.malformed }
        return shared.withUnsafeBytes { Data($0) }
    }

    // MARK: AES-256-GCM

    /// `0x01 || nonce || AES-GCM(key, nonce, plaintext, aad)`.
    static func encrypt(key: Data, _ plaintext: Data, aad: Data? = nil) throws -> Data {
        Data([format]) + (try seal(key: key, plaintext, aad: aad))
    }

    /// Reverses `encrypt`.
    static func decrypt(key: Data, _ sealed: Data, aad: Data? = nil) throws -> Data {
        guard let first = sealed.first else { throw ProtocolError.malformed }
        guard first == format else { throw ProtocolError.unknownFormat }
        guard sealed.count >= 1 + nonceLength + tagLength else { throw ProtocolError.malformed }
        return try open(key: key, sealed.dropFirst(), aad: aad)
    }

    /// nonce || ciphertext || tag.
    private static func seal(key: Data, _ plaintext: Data, aad: Data?) throws -> Data {
        let nonce = try AES.GCM.Nonce(data: randomBytes(nonceLength))
        let box = try AES.GCM.seal(plaintext, using: SymmetricKey(data: key), nonce: nonce,
                                   authenticating: aad ?? Data())
        guard let combined = box.combined else { throw ProtocolError.malformed }
        return combined
    }

    private static func open(key: Data, _ combined: Data, aad: Data?) throws -> Data {
        do {
            let box = try AES.GCM.SealedBox(combined: Data(combined))
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad ?? Data())
        } catch {
            throw ProtocolError.doesNotDecrypt
        }
    }

    // MARK: Sealing to one phone

    /// Encrypts `plaintext` so only the holder of `recipientPublicKey`'s
    /// private key can read it: `0x01 || len(e) (2 bytes, big-endian) || e ||
    /// nonce || AES-GCM(key, nonce, plaintext)`, where `e` is a new ephemeral
    /// public key and key = HKDF(ECDH, salt = e || recipient, "rockgel/seal/v1").
    static func seal(to recipientPublicKey: Data, _ plaintext: Data) throws -> Data {
        let ephemeral = newAgreementKey()
        let key = sealKey(
            shared: try ecdh(privateKey: ephemeral.privateKey, theirPublicKey: recipientPublicKey),
            ephemeral: ephemeral.publicKey,
            recipient: recipientPublicKey
        )
        let length = ephemeral.publicKey.count
        return Data([format, UInt8(length >> 8), UInt8(length & 0xFF)]) + ephemeral.publicKey
            + (try seal(key: key, plaintext, aad: nil))
    }

    /// Opens what `seal(to:_:)` made for this phone.
    static func open(privateKey: Data, publicKey: Data, _ sealed: Data) throws -> Data {
        let bytes = [UInt8](sealed)
        guard let first = bytes.first else { throw ProtocolError.malformed }
        guard first == format else { throw ProtocolError.unknownFormat }
        guard bytes.count >= 3 else { throw ProtocolError.malformed }
        let length = Int(bytes[1]) << 8 | Int(bytes[2])
        guard length > 0, length <= 256, bytes.count >= 3 + length + nonceLength + tagLength else {
            throw ProtocolError.malformed
        }
        let ephemeral = Data(bytes[3..<(3 + length)])
        let key = sealKey(
            shared: try ecdh(privateKey: privateKey, theirPublicKey: ephemeral),
            ephemeral: ephemeral,
            recipient: publicKey
        )
        return try open(key: key, Data(bytes[(3 + length)...]), aad: nil)
    }

    private static func sealKey(shared: Data, ephemeral: Data, recipient: Data) -> Data {
        hkdf(ikm: shared, salt: ephemeral + recipient, info: Data("rockgel/seal/v1".utf8))
    }

    // MARK: Encodings

    /// Unpadded base64url, the protocol's text form of binary values.
    static func b64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Reverses `b64`, optionally checking the length.
    static func unb64(_ text: String, length: Int? = nil) throws -> Data {
        guard text.allSatisfy({ $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII || $0 == "-" || $0 == "_" })
        else { throw ProtocolError.malformed }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { throw ProtocolError.malformed }
        if let length, data.count != length { throw ProtocolError.malformed }
        return data
    }
}
