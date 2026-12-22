//
//  BackupCrypto.swift
//  Project iRockgel
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif

/// Encrypts and decrypts backups with a recovery code (SRS R10.5), exactly
/// as the Android app does (docs/backup-format.md), so a backup made on one
/// opens on the other (SRS R10.8):
/// - The recovery code is turned into a 256-bit key with PBKDF2-HMAC-SHA256
///   and a random salt.
/// - The data is encrypted with AES-256-GCM, laid out as
///   nonce (12 bytes) + ciphertext + tag (16 bytes), with the associated
///   data "rockgel-backup-v1".
nonisolated enum BackupCrypto {
    /// The letters a recovery code uses: no 0/O or 1/I, which are easy to mix up.
    static let codeAlphabet = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    /// 24 characters from 32 choices: 120 bits, far too many to guess.
    static let codeLength = 24

    /// PBKDF2 rounds, the same as Android's.
    static let defaultIterations = 100_000

    /// Round counts outside this range mean the file was tampered with.
    static let allowedIterations = 1_000...10_000_000

    static let saltLength = 16
    private static let nonceLength = 12
    private static let tagLength = 16
    private static let associatedData = Data("rockgel-backup-v1".utf8)

    /// The recovery code doesn't open the data, or the data was changed.
    /// GCM can't tell the two apart.
    struct WrongCode: Error {}

    /// A new random recovery code, without dashes.
    static func generateRecoveryCode() -> String {
        var generator = SystemRandomNumberGenerator()
        return String((0..<codeLength).map { _ in codeAlphabet.randomElement(using: &generator)! })
    }

    /// What the user typed, as the code itself: capital letters, with spaces
    /// and dashes removed. Doesn't check that it is valid.
    static func normalize(_ input: String) -> String {
        String(input.uppercased().filter { $0 != "-" && !$0.isWhitespace })
    }

    /// The code in groups of four, e.g. "ABCD-EFGH-…", for reading and
    /// copying out by hand.
    static func format(_ code: String) -> String {
        let characters = Array(normalize(code))
        return stride(from: 0, to: characters.count, by: 4)
            .map { String(characters[$0..<min($0 + 4, characters.count)]) }
            .joined(separator: "-")
    }

    /// True if `input` could be a recovery code.
    static func isValid(_ input: String) -> Bool {
        let code = normalize(input)
        return code.count == codeLength && code.allSatisfy(codeAlphabet.contains)
    }

    /// A new random salt for one backup.
    static func newSalt() -> Data {
        randomBytes(saltLength)
    }

    static func encrypt(_ plain: Data, code: String, salt: Data, iterations: Int) throws -> Data {
        let key = deriveKey(code: code, salt: salt, iterations: iterations)
        let sealed = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: randomBytes(nonceLength)),
                                      authenticating: associatedData)
        guard let combined = sealed.combined else { throw WrongCode() }
        return combined
    }

    /// - Throws: `WrongCode` if the code is wrong or the data was changed.
    static func decrypt(_ sealed: Data, code: String, salt: Data, iterations: Int) throws -> Data {
        guard sealed.count >= nonceLength + tagLength else { throw WrongCode() }
        let key = deriveKey(code: code, salt: salt, iterations: iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: sealed)
            return try AES.GCM.open(box, using: key, authenticating: associatedData)
        } catch {
            throw WrongCode()
        }
    }

    /// PBKDF2-HMAC-SHA256 over the normalized code's ASCII bytes.
    static func deriveKey(code: String, salt: Data, iterations: Int) -> SymmetricKey {
        SymmetricKey(data: pbkdf2SHA256(password: Data(normalize(code).utf8), salt: salt,
                                        iterations: iterations, length: 32))
    }

    static func pbkdf2SHA256(password: Data, salt: Data, iterations: Int, length: Int) -> Data {
        #if canImport(CommonCrypto)
        var derived = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBytes { passwordBytes in
            salt.withUnsafeBytes { saltBytes in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBytes.baseAddress?.assumingMemoryBound(to: CChar.self), password.count,
                    saltBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                    &derived, length
                )
            }
        }
        precondition(status == kCCSuccess, "PBKDF2 failed")
        return Data(derived)
        #else
        // Where CommonCrypto isn't available (tests on Linux): RFC 8018 by hand.
        let key = SymmetricKey(data: password)
        var output = Data()
        var block: UInt32 = 1
        while output.count < length {
            var blockSalt = salt
            withUnsafeBytes(of: block.bigEndian) { blockSalt.append(contentsOf: $0) }
            var u = Data(HMAC<SHA256>.authenticationCode(for: blockSalt, using: key))
            var t = [UInt8](u)
            for _ in 1..<iterations {
                u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                for (index, byte) in u.enumerated() { t[index] ^= byte }
            }
            output.append(contentsOf: t)
            block += 1
        }
        return output.prefix(length)
        #endif
    }

    static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
    }
}
