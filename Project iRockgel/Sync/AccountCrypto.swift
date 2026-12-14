//
//  AccountCrypto.swift
//  Project iRockgel
//

import CryptoKit
import Foundation

/// The cryptography of accounts (docs/cloud-api.md in the server
/// repository, "Keys made from the password", "The keyring", "Proof of
/// work"; SRS R12.3). The password and the recovery code never leave the
/// phone: they become a login key, which is sent, and an unlock key, which
/// opens the account key `A`, which opens the keyring.
///
/// The Android app and the web portal make the same bytes.
nonisolated enum AccountCrypto {
    static let iterations = 600_000

    private static let keyringAAD = Data("rockgel/keyring/v1".utf8)
    private static let passwordAAD = Data("rockgel/account-key/password".utf8)
    private static let recoveryAAD = Data("rockgel/account-key/recovery".utf8)

    /// The two keys made from a password or a recovery code.
    struct Keys {
        let login: Data
        let unlock: Data

        var loginHash: Data { GroupCrypto.sha256(login) }
    }

    /// The keys made from `password` for `username` (slow: about a second,
    /// so call it off the main actor). The password is used in Unicode NFC,
    /// so the same password typed on any keyboard gives the same keys.
    static func passwordKeys(username: String, password: String, iterations: Int = iterations) throws -> Keys {
        let salt = GroupCrypto.sha256(Data(("rockgel/account/v1/" + username.lowercased()).utf8))
        let nfc = Data(password.precomposedStringWithCanonicalMapping.utf8)
        let master = try PBKDF2.sha256(password: nfc, salt: salt, iterations: iterations, length: 32)
        return Keys(
            login: GroupCrypto.derive(master, "rockgel/account/login"),
            unlock: GroupCrypto.derive(master, "rockgel/account/unlock")
        )
    }

    /// The keys made from a recovery code, in any form the user typed it.
    static func recoveryKeys(username: String, code: String, iterations: Int = iterations) throws -> Keys {
        let salt = GroupCrypto.sha256(Data(("rockgel/account/recovery/v1/" + username.lowercased()).utf8))
        let normalized = Data(RecoveryCode.normalize(code).utf8)
        let master = try PBKDF2.sha256(password: normalized, salt: salt, iterations: iterations, length: 32)
        return Keys(
            login: GroupCrypto.derive(master, "rockgel/account/recovery-login"),
            unlock: GroupCrypto.derive(master, "rockgel/account/recovery-unlock")
        )
    }

    static func wrapByPassword(unlock: Data, accountKey: Data) throws -> Data {
        try GroupCrypto.encrypt(key: unlock, plaintext: accountKey, aad: passwordAAD)
    }

    static func wrapByRecovery(unlock: Data, accountKey: Data) throws -> Data {
        try GroupCrypto.encrypt(key: unlock, plaintext: accountKey, aad: recoveryAAD)
    }

    /// - Throws: `GroupProtocolError` if `unlock` doesn't open it (a wrong password, in practice).
    static func unwrapByPassword(unlock: Data, wrapped: Data) throws -> Data {
        try GroupCrypto.decrypt(key: unlock, sealed: wrapped, aad: passwordAAD)
    }

    static func unwrapByRecovery(unlock: Data, wrapped: Data) throws -> Data {
        try GroupCrypto.decrypt(key: unlock, sealed: wrapped, aad: recoveryAAD)
    }

    static func sealKeyring(accountKey: Data, keyring: Keyring) throws -> Data {
        try GroupCrypto.encrypt(key: accountKey, plaintext: GroupJSON.encode(keyring), aad: keyringAAD)
    }

    static func openKeyring(accountKey: Data, sealed: Data) throws -> Keyring {
        try GroupJSON.decode(Keyring.self, from: GroupCrypto.decrypt(key: accountKey, sealed: sealed, aad: keyringAAD))
    }

    // MARK: Proof of work

    /// The smallest counter for which SHA-256("rockgel/account/pow" ||
    /// `challenge` || counter) starts with `bits` zero bits: a few seconds of
    /// work before creating an account (SRS R12.2c). Stops if the task is
    /// cancelled.
    ///
    /// - Returns: the counter as 8 big-endian bytes.
    static func solveProofOfWork(challenge: Data, bits: Int) throws -> Data {
        guard (0...64).contains(bits) else { throw GroupProtocolError.invalid("Bad proof of work") }
        var prefix = SHA256()
        prefix.update(data: Data("rockgel/account/pow".utf8))
        prefix.update(data: challenge)
        var counter: UInt64 = 0
        while true {
            let bytes = GroupCrypto.long8(counter)
            var hasher = prefix
            hasher.update(data: bytes)
            if leadingZeroBits(Data(hasher.finalize())) >= bits {
                return bytes
            }
            counter += 1
            if counter & 0xFFFF == 0 {
                try Task.checkCancellation()
            }
        }
    }

    static func leadingZeroBits(_ hash: Data) -> Int {
        var count = 0
        for byte in hash {
            if byte == 0 {
                count += 8
                continue
            }
            return count + byte.leadingZeroBitCount
        }
        return count
    }

    // MARK: Usernames and passwords

    /// 3 to 30 letters, digits and "_" (cloud-api.md, "Conventions").
    static func isValidUsername(_ username: String) -> Bool {
        (3...30).contains(username.unicodeScalars.count) && username.unicodeScalars.allSatisfy { scalar in
            let value = scalar.value
            return (97...122).contains(value) || (65...90).contains(value) || (48...57).contains(value) || value == 95
        }
    }

    static let minPasswordCharacters = 10

    enum PasswordProblem {
        case tooShort
        case tooCommon
    }

    /// Why a new password isn't allowed (SRS R12.2a); nil if it is.
    static func passwordProblem(username: String, password: String) -> PasswordProblem? {
        if password.unicodeScalars.count < minPasswordCharacters {
            return .tooShort
        }
        let lower = password.lowercased()
        if commonPasswords.contains(lower) || (!username.isEmpty && lower.contains(username.lowercased()))
            || Set(password).count <= 2 {
            return .tooCommon
        }
        return nil
    }

    /// A hint under a new password field, or nil if it's fine.
    static func passwordHint(username: String, password: String) -> String? {
        if password.isEmpty {
            return "At least \(minPasswordCharacters) characters. A few words make a good password."
        }
        switch passwordProblem(username: username, password: password) {
        case .tooShort: return "At least \(minPasswordCharacters) characters."
        case .tooCommon: return "That password is too easy to guess. Try a few unrelated words."
        case nil: return nil
        }
    }

    /// Passwords of 10 or more characters that are among the most often
    /// used: the same list as the Android app's.
    private static let commonPasswords: Set<String> = [
        "1234567890", "12345678910", "123456789a", "0123456789", "0987654321", "1111111111", "1234512345",
        "qwertyuiop", "qwertyuiop1", "1q2w3e4r5t", "1qaz2wsx3edc", "qazwsxedcrfv", "asdfghjkl1", "zxcvbnm123",
        "password12", "password123", "password1234", "passw0rd123", "iloveyou12", "iloveyou123", "princess12",
        "football12", "baseball12", "basketball", "superman12", "sunshine12", "welcome123", "letmein123",
        "trustno123", "dragon1234", "monkey1234", "starwars12", "whatever12", "michael123", "jennifer12",
        "abcdefghij", "abc1234567", "abcd123456", "a123456789", "q123456789", "admin12345", "administrator",
        "changeme12", "qwerty1234", "qwerty12345", "qwerty123456", "1234qwerty", "computer12", "internet12",
        "liverpool1", "chelsea123", "arsenal123", "manchester", "elizabeth1", "christopher", "jessica123",
        "babygirl12", "lovely1234", "loveyou123", "mylove1234", "wedding123", "wedding2026", "wedding2027",
        "wedding2028", "bride12345", "groom12345", "ourwedding", "justmarried", "mrandmrs123", "happilyeverafter",
        "rockgel123", "rockgel1234", "summer2026", "summer2027", "spring2027", "autumn2027", "winter2027",
        "november11", "september1", "december12", "1234567891", "9876543210", "1122334455", "1212121212",
        "1q2w3e4r5t6y", "zaq12wsxcde", "pa55word12", "p@ssw0rd12", "p@ssword123", "secret1234", "mustang123",
        "shadow1234", "master1234", "hello12345", "freedom123", "flower1234", "cookie1234", "pokemon123"
    ]
}
