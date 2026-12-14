//
//  Accounts.swift
//  Project iRockgel
//

import Foundation

/// This device's account (SRS R12): who it is signed in as, its own device
/// secrets, and the account's keyring. Kept in the Keychain.
nonisolated struct AccountState: Codable, Equatable, Sendable {
    var server: String
    var username: String
    /// The server's id for the account, base64url.
    var accountId: String
    /// This device's id, base64url; the same id stamps its changes and names
    /// it in the roster and on the server.
    var deviceId: String
    var deviceName: String
    /// `P`, whose device key is this device's access.
    var deviceSecret: String
    /// This device's own signing key (PKCS#8), not the member's.
    var deviceSigningPrivate: String
    var deviceSigningPub: String
    /// `A`, which encrypts the keyring.
    var accountKey: String
    var keyring: Keyring
    var keyringVersion: Int64

    var device: DeviceSecret {
        get throws { try DeviceSecret(GroupCrypto.unb64(deviceSecret, length: secretBytes)) }
    }

    /// This device's server access.
    var key: Data {
        get throws { try device.deviceKey }
    }

    var accountKeyBytes: Data {
        get throws { try GroupCrypto.unb64(accountKey, length: secretBytes) }
    }

    /// The account's backup key, which encrypts its cloud backups (SRS R11.7h).
    var backupKey: Data {
        get throws { try GroupCrypto.unb64(keyring.backupKey, length: secretBytes) }
    }
}

/// A device's new secrets, made before it signs in: the device secret and
/// signing key pair ("Device ids, keys and certificates").
nonisolated struct NewDevice: Sendable {
    static let maxNameCharacters = 40

    let id: String
    let name: String
    let secret: DeviceSecret
    let signingPrivate: String
    let signingPub: String

    init(id: String, name: String) {
        self.id = id
        self.name = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameCharacters))
        secret = DeviceSecret.generate()
        let signing = GroupCrypto.newKeyPair()
        signingPrivate = GroupCrypto.b64(signing.privateDER)
        signingPub = GroupCrypto.b64(signing.publicDER)
    }

    var body: CloudAPI.DeviceBody {
        CloudAPI.DeviceBody(id: id, keyHash: GroupCrypto.b64(secret.deviceKeyHash), name: name)
    }
}

/// The account key didn't open with the password or recovery code given.
nonisolated struct WrongPasswordError: Error {}

/// Creating accounts, signing in and keeping the keyring (docs/cloud-api.md,
/// "Accounts"; docs/sync-protocol.md, "Accounts and devices"). The password
/// steps take about a second each and run off the main actor.
nonisolated enum Accounts {
    private static let keyringRetries = 5

    /// The password keys, made off the main actor.
    static func passwordKeys(username: String, password: String, iterations: Int = AccountCrypto.iterations) async throws -> AccountCrypto.Keys {
        try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.passwordKeys(username: username, password: password, iterations: iterations)
        }.value
    }

    /// The recovery code keys, made off the main actor.
    static func recoveryKeys(username: String, code: String, iterations: Int = AccountCrypto.iterations) async throws -> AccountCrypto.Keys {
        try await Task.detached(priority: .userInitiated) {
            try AccountCrypto.recoveryKeys(username: username, code: code, iterations: iterations)
        }.value
    }

    /// Creates an account on `server` with `device` as its first device: a
    /// few seconds of proof of work, then a new account key, keyring and
    /// wrapped keys.
    ///
    /// - Parameter recoveryCode: the recovery code to show the user (SRS R12.3c).
    /// - Throws: `ServerError` 409 if the username is taken.
    static func create(
        server: String, username: String, password: String, recoveryCode: String, device: NewDevice,
        iterations: Int = AccountCrypto.iterations
    ) async throws -> AccountState {
        let api = CloudAPI(server)
        let passwordKeys = try await passwordKeys(username: username, password: password, iterations: iterations)
        let recoveryKeys = try await recoveryKeys(username: username, code: recoveryCode, iterations: iterations)
        let accountKey = GroupCrypto.randomBytes(secretBytes)
        let keyring = Keyring.generate()
        let sealed = try AccountCrypto.sealKeyring(accountKey: accountKey, keyring: keyring)

        var attempt = 0
        while true {
            let challenge = try await api.challenge()
            let challengeBytes = try GroupCrypto.unb64(challenge.challenge)
            let bits = challenge.bits
            let counter = try await Task.detached(priority: .userInitiated) {
                try AccountCrypto.solveProofOfWork(challenge: challengeBytes, bits: bits)
            }.value
            do {
                let created = try await api.createAccount(
                    username: username,
                    challenge: challengeBytes,
                    counter: counter,
                    loginKeyHash: passwordKeys.loginHash,
                    recoveryKeyHash: recoveryKeys.loginHash,
                    wrappedByPassword: try AccountCrypto.wrapByPassword(unlock: passwordKeys.unlock, accountKey: accountKey),
                    wrappedByRecovery: try AccountCrypto.wrapByRecovery(unlock: recoveryKeys.unlock, accountKey: accountKey),
                    keyring: sealed,
                    device: device.body
                )
                return state(
                    server: server, username: username, accountID: created.accountID, device: device,
                    accountKey: accountKey, keyring: keyring, version: created.keyringVersion
                )
            } catch let error as ServerError where error.status == 403 && attempt < 1 {
                // The challenge ran out while the work was done: once more.
                attempt += 1
            }
        }
    }

    /// Where signing in is up to.
    enum SignInProgress: Sendable {
        case done(AccountState)
        /// Show the code and wait for a signed-in device to approve (SRS R12.5).
        case needsApproval(PendingSignIn)
    }

    /// A sign-in waiting for approval. Kept only in memory: it holds the
    /// unlock key, and an approval lasts 10 minutes.
    struct PendingSignIn: Sendable {
        let server: String
        let username: String
        let device: NewDevice
        let unlock: Data
        let approval: Data
        let code: String
    }

    /// Signs `device` in with the password, or with the recovery code if
    /// `recovery` (which needs no approval; the app then asks for a new password).
    ///
    /// - Throws: `ServerError` 401 for a wrong username, password or code;
    ///   `WrongPasswordError` if the server's wrapped key doesn't open.
    static func signIn(
        server: String, username: String, secret: String, recovery: Bool, device: NewDevice,
        iterations: Int = AccountCrypto.iterations
    ) async throws -> SignInProgress {
        let keys: AccountCrypto.Keys
        if recovery {
            keys = try await recoveryKeys(username: username, code: secret, iterations: iterations)
        } else {
            keys = try await passwordKeys(username: username, password: secret, iterations: iterations)
        }
        let answer = try await CloudAPI(server).signIn(username: username, loginKey: keys.login, recovery: recovery, device: device.body)
        switch answer {
        case .done:
            return .done(try await open(server: server, username: username, device: device, unlock: keys.unlock, recovery: recovery, answer: answer))
        case .needsApproval(let approval, let code, _):
            return .needsApproval(PendingSignIn(
                server: server, username: username, device: device, unlock: keys.unlock, approval: approval, code: code
            ))
        }
    }

    /// Checks a sign-in waiting for approval: the account once approved, nil while waiting.
    ///
    /// - Throws: `ServerError` 410 if it was declined or expired.
    static func poll(_ pending: PendingSignIn) async throws -> AccountState? {
        guard let answer = try await CloudAPI(pending.server).waitForApproval(pending.approval) else { return nil }
        return try await open(
            server: pending.server, username: pending.username, device: pending.device,
            unlock: pending.unlock, recovery: false, answer: answer
        )
    }

    private static func open(
        server: String, username: String, device: NewDevice, unlock: Data, recovery: Bool, answer: CloudAPI.SignIn
    ) async throws -> AccountState {
        guard case .done(let accountID, let wrappedKey, let sealedKeyring, let keyringVersion) = answer else {
            throw UnreadableAnswer()
        }
        let accountKey: Data
        do {
            if recovery {
                accountKey = try AccountCrypto.unwrapByRecovery(unlock: unlock, wrapped: wrappedKey)
            } else {
                accountKey = try AccountCrypto.unwrapByPassword(unlock: unlock, wrapped: wrappedKey)
            }
        } catch {
            // The server accepted the login key, so this shouldn't happen; sign out again.
            try? await CloudAPI(server).signOut(key: device.secret.deviceKey)
            throw WrongPasswordError()
        }
        let keyring = try AccountCrypto.openKeyring(accountKey: accountKey, sealed: sealedKeyring)
        return state(
            server: server, username: username, accountID: accountID, device: device,
            accountKey: accountKey, keyring: keyring, version: keyringVersion
        )
    }

    private static func state(
        server: String, username: String, accountID: Data, device: NewDevice,
        accountKey: Data, keyring: Keyring, version: Int64
    ) -> AccountState {
        AccountState(
            server: server,
            username: username,
            accountId: GroupCrypto.b64(accountID),
            deviceId: device.id,
            deviceName: device.name,
            deviceSecret: GroupCrypto.b64(device.secret.bytes),
            deviceSigningPrivate: device.signingPrivate,
            deviceSigningPub: device.signingPub,
            accountKey: GroupCrypto.b64(accountKey),
            keyring: keyring,
            keyringVersion: version
        )
    }

    /// The keyring as the server has it now.
    static func refreshKeyring(_ account: AccountState) async throws -> AccountState {
        let (sealed, version) = try await CloudAPI(account.server).keyring(key: try account.key)
        if version == account.keyringVersion {
            return account
        }
        var fresh = account
        fresh.keyring = try AccountCrypto.openKeyring(accountKey: try account.accountKeyBytes, sealed: sealed)
        fresh.keyringVersion = version
        return fresh
    }

    /// Changes the keyring with `change` and writes it back. If another
    /// device changed it first, reads the newer one and applies `change` to
    /// that instead, so neither device's change is lost.
    static func updateKeyring(_ account: AccountState, change: (Keyring) -> Keyring) async throws -> AccountState {
        let api = CloudAPI(account.server)
        let accountKey = try account.accountKeyBytes
        var current = account
        for _ in 0..<keyringRetries {
            let next = change(current.keyring)
            if next == current.keyring {
                return current
            }
            do {
                let sealed = try AccountCrypto.sealKeyring(accountKey: accountKey, keyring: next)
                let version = try await api.putKeyring(key: try current.key, sealed: sealed, baseVersion: current.keyringVersion)
                current.keyring = next
                current.keyringVersion = version
                return current
            } catch let error as ServerError where error.isConflict {
                current = try await refreshKeyring(current)
            }
        }
        throw ServerError(status: 409)
    }

    /// Changes the password. `proof` is the current password, or the
    /// recovery code if `recovery`. The account key stays the same, so the
    /// other devices stay signed in (SRS R12.6).
    static func changePassword(_ account: AccountState, proof: String, recovery: Bool, newPassword: String) async throws {
        let proofKeys: AccountCrypto.Keys
        if recovery {
            proofKeys = try await recoveryKeys(username: account.username, code: proof)
        } else {
            proofKeys = try await passwordKeys(username: account.username, password: proof)
        }
        let newKeys = try await passwordKeys(username: account.username, password: newPassword)
        let wrapped = try AccountCrypto.wrapByPassword(unlock: newKeys.unlock, accountKey: try account.accountKeyBytes)
        try await CloudAPI(account.server).changePassword(
            key: try account.key, proof: proofKeys.login, recovery: recovery,
            newLoginKeyHash: newKeys.loginHash, wrappedByPassword: wrapped
        )
    }

    /// Replaces the recovery code with `newCode`, proven by the password.
    static func changeRecoveryCode(_ account: AccountState, password: String, newCode: String) async throws {
        let passwordKeys = try await passwordKeys(username: account.username, password: password)
        let recoveryKeys = try await recoveryKeys(username: account.username, code: newCode)
        let wrapped = try AccountCrypto.wrapByRecovery(unlock: recoveryKeys.unlock, accountKey: try account.accountKeyBytes)
        try await CloudAPI(account.server).changeRecovery(
            key: try account.key, currentLoginKey: passwordKeys.login,
            recoveryKeyHash: recoveryKeys.loginHash, wrappedByRecovery: wrapped
        )
    }

    /// The login key for `password`, for the calls that ask for it again.
    static func loginKey(_ account: AccountState, password: String) async throws -> Data {
        try await passwordKeys(username: account.username, password: password).login
    }
}
