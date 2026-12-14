//
//  BackupCrypto.swift
//  Project iRockgel
//

import CommonCrypto
import CryptoKit
import Foundation
import Security

/// Encrypts and decrypts backups (SRS R10.5), exactly as the Android app
/// does, so either app opens the other's files (SRS R10.8):
/// - a recovery code becomes a 256-bit key with PBKDF2-HMAC-SHA256 and a
///   random salt;
/// - the data is encrypted with AES-256-GCM, laid out as
///   nonce (12 bytes) || ciphertext || tag (16 bytes), with the associated
///   data "rockgel-backup-v1".
///
/// A cloud backup uses the account's 32-byte backup key as it is
/// (SRS R11.7h), with the same cipher and layout.
nonisolated enum BackupCrypto {
    /// PBKDF2 rounds for new backups, as on Android.
    static let defaultIterations = 100_000

    /// Round counts a reader accepts. Anything else means the file was
    /// tampered with.
    static let acceptedIterations = 1_000...10_000_000

    static let saltLength = 16
    private static let nonceLength = 12
    private static let tagLength = 16

    private static let associatedData = Data("rockgel-backup-v1".utf8)

    /// The code doesn't open the data, or the data was changed: GCM can't
    /// tell the two apart.
    struct WrongKey: Error {}

    /// A new random salt for one backup.
    static func newSalt() -> Data {
        SecureRandom.bytes(saltLength)
    }

    /// Encrypts `plain` with a recovery code.
    static func encrypt(_ plain: Data, code: String, salt: Data, iterations: Int) throws -> Data {
        try seal(plain, key: deriveKey(code: code, salt: salt, iterations: iterations))
    }

    /// Decrypts what `encrypt` made.
    ///
    /// - Throws: `WrongKey` if the code is wrong or the data was changed.
    static func decrypt(_ sealed: Data, code: String, salt: Data, iterations: Int) throws -> Data {
        try open(sealed, key: deriveKey(code: code, salt: salt, iterations: iterations))
    }

    /// Encrypts `plain` with a 32-byte key used as it is: the account's
    /// backup key, for cloud backups.
    static func encrypt(_ plain: Data, key: Data) throws -> Data {
        guard key.count == 32 else { throw WrongKey() }
        return try seal(plain, key: SymmetricKey(data: key))
    }

    /// Decrypts what `encrypt(_:key:)` made.
    static func decrypt(_ sealed: Data, key: Data) throws -> Data {
        guard key.count == 32 else { throw WrongKey() }
        return try open(sealed, key: SymmetricKey(data: key))
    }

    private static func seal(_ plain: Data, key: SymmetricKey) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(), authenticating: associatedData)
        // nonce || ciphertext || tag, with the default 12-byte nonce.
        guard let combined = box.combined else { throw WrongKey() }
        return combined
    }

    private static func open(_ sealed: Data, key: SymmetricKey) throws -> Data {
        guard sealed.count >= nonceLength + tagLength else { throw WrongKey() }
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: key, authenticating: associatedData)
        } catch {
            throw WrongKey()
        }
    }

    /// PBKDF2-HMAC-SHA256 over the normalized code's ASCII bytes: 32 bytes.
    static func deriveKey(code: String, salt: Data, iterations: Int) throws -> SymmetricKey {
        let password = Data(RecoveryCode.normalize(code).utf8)
        return SymmetricKey(data: try PBKDF2.sha256(password: password, salt: salt, iterations: iterations, length: 32))
    }
}

/// PBKDF2-HMAC-SHA256 from CommonCrypto, which iOS has built in.
nonisolated enum PBKDF2 {
    struct Failed: Error {}

    static func sha256(password: Data, salt: Data, iterations: Int, length: Int) throws -> Data {
        guard iterations > 0, let rounds = UInt32(exactly: iterations) else { throw Failed() }
        var derived = Data(count: length)
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            password.withUnsafeBytes { passwordBytes in
                salt.withUnsafeBytes { saltBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                        password.count,
                        saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        rounds,
                        derivedBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        length
                    )
                }
            }
        }
        guard status == Int32(kCCSuccess) else { throw Failed() }
        return derived
    }
}

/// Random bytes from the system's secure generator.
nonisolated enum SecureRandom {
    static func bytes(_ count: Int) -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, count, buffer.baseAddress!)
        }
        precondition(status == errSecSuccess, "No secure random bytes")
        return data
    }

    /// A random number in `0..<upperBound`, with no bias.
    static func number(below upperBound: Int) -> Int {
        var generator = SystemRandomNumberGenerator()
        return Int.random(in: 0..<upperBound, using: &generator)
    }
}

/// A phone's backup recovery code (SRS R10.5a): 24 characters from an
/// alphabet without 0, O, 1 or I, shown in groups of four.
nonisolated enum RecoveryCode {
    static let alphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")
    static let length = 24

    /// A new random code, without dashes.
    static func generate() -> String {
        String((0..<length).map { _ in alphabet[SecureRandom.number(below: alphabet.count)] })
    }

    /// What the user typed as the code itself: capital letters, with spaces
    /// and dashes removed. Doesn't check that it is valid.
    static func normalize(_ input: String) -> String {
        input.uppercased().filter { $0 != "-" && !$0.isWhitespace }
    }

    /// True if `input` could be a recovery code.
    static func isValid(_ input: String) -> Bool {
        let code = normalize(input)
        return code.count == length && code.allSatisfy { alphabet.contains($0) }
    }

    /// The code in groups of four, e.g. "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ".
    static func formatted(_ code: String) -> String {
        let characters = Array(normalize(code))
        return stride(from: 0, to: characters.count, by: 4)
            .map { String(characters[$0..<min($0 + 4, characters.count)]) }
            .joined(separator: "-")
    }
}

/// A fixed UUID made from any text, for IDs in a file that aren't UUIDs:
/// the first 16 bytes of SHA-256, marked as a name-based UUID.
nonisolated enum NameBasedUUID {
    static func make(from text: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("rockgel/id/\(text)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50 // version 5 style
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}
