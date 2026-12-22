//
//  Accounts.swift
//  Project iRockgel
//

import Foundation

/// This phone's account (SRS R12): who it is signed in as, its own device
/// secrets, and the account's keyring. Kept in the Keychain, on this phone
/// only (`AccountStore`).
nonisolated struct AccountState: Codable, Equatable, Sendable {
    var server: String
    var username: String
    /// The server's id for the account, base64url.
    var accountID: String
    /// This phone's id; it also names the phone on the server and in a team.
    var deviceID: String
    var deviceName: String
    /// `P`, whose device key is this phone's access to the server.
    var deviceSecret: Data
    /// This phone's own signing key pair (PKCS#8 and X.509), not the member's.
    var deviceSigningPrivate: Data
    var deviceSigningPublic: Data
    /// `A`, which encrypts the keyring.
    var accountKey: Data
    var keyring: Keyring
    var keyringVersion: Int64

    /// The device key, sent as `Authorization: Bearer`.
    var key: Data { Accounts.deviceKey(deviceSecret) }
}

/// A phone's new secrets, made before it signs in ("Device ids, keys and
/// certificates" in docs/sync-protocol.md).
nonisolated struct NewDevice: Sendable {
    static let maxNameLength = 40

    let id: String
    let name: String
    let secret: Data
    let signingPrivate: Data
    let signingPublic: Data

    init(id: String, name: String) {
        self.id = id
        self.name = Self.cleanName(name)
        secret = GroupCrypto.randomBytes(32)
        (signingPrivate, signingPublic) = GroupCrypto.newSigningKey()
    }

    /// `name` as the server takes it: trimmed, without control characters,
    /// and at most 40 Unicode scalars (the server counts those, not the
    /// characters a person sees), never cutting a character in two.
    static func cleanName(_ name: String) -> String {
        let visible = String(String.UnicodeScalarView(name.unicodeScalars.filter {
            $0.properties.generalCategory != .control // Cc, as Go's unicode.IsControl
        })).trimmingCharacters(in: .whitespacesAndNewlines)
        var result = ""
        var scalars = 0
        for character in visible {
            scalars += character.unicodeScalars.count
            if scalars > maxNameLength { break }
            result.append(character)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: AccountAPI.DeviceBody {
        AccountAPI.DeviceBody(id: id, keyHash: GroupCrypto.b64(GroupCrypto.sha256(Accounts.deviceKey(secret))), name: name)
    }
}

/// The account key didn't open with the password or recovery code given.
nonisolated struct WrongPassword: Error {}

/// Creating accounts, signing in and keeping the keyring (docs/cloud-api.md,
/// "Accounts"). The password steps take about a second each, and creating an
/// account a few seconds of proof of work, so these run off the main actor.
nonisolated enum Accounts {
    private static let keyringRetries = 5

    static func deviceKey(_ secret: Data) -> Data {
        GroupCrypto.derive(secret, "rockgel/device/access")
    }

    /// Creates an account on `server` with `device` as its first device.
    ///
    /// - Parameter recoveryCode: the code to show the user once (R12.3c).
    /// - Throws: `AccountAPI.ServerError` 409 if the username is taken.
    @concurrent
    static func create(
        server: String, username: String, password: String, recoveryCode: String, device: NewDevice,
        iterations: Int = AccountCrypto.iterations
    ) async throws -> AccountState {
        let api = AccountAPI(server: server)
        let passwordKeys = AccountCrypto.passwordKeys(username: username, password: password, iterations: iterations)
        let recoveryKeys = AccountCrypto.recoveryKeys(username: username, code: recoveryCode, iterations: iterations)
        let accountKey = GroupCrypto.randomBytes(32)
        let keyring = Keyring.generate()
        let sealed = try AccountCrypto.sealKeyring(accountKey: accountKey, keyring)
        let wrappedByPassword = try AccountCrypto.wrapByPassword(unlock: passwordKeys.unlock, accountKey: accountKey)
        let wrappedByRecovery = try AccountCrypto.wrapByRecovery(unlock: recoveryKeys.unlock, accountKey: accountKey)

        var attempt = 0
        while true {
            let challenge = try await api.challenge()
            guard let challengeBytes = try? GroupCrypto.unb64(challenge.challenge),
                  (0...64).contains(challenge.bits)
            else { throw AccountAPI.ConnectionError() }
            let counter = try AccountCrypto.solveProofOfWork(challenge: challengeBytes, bits: challenge.bits) {
                Task.isCancelled
            }
            do {
                let (accountID, version) = try await api.createAccount(
                    username: username, challenge: challengeBytes, counter: counter,
                    loginKeyHash: passwordKeys.loginHash, recoveryKeyHash: recoveryKeys.loginHash,
                    wrappedByPassword: wrappedByPassword, wrappedByRecovery: wrappedByRecovery,
                    keyring: sealed, device: device.body
                )
                return state(server: server, username: username, accountID: accountID, device: device,
                             accountKey: accountKey, keyring: keyring, version: version)
            } catch let error as AccountAPI.ServerError where error.status == 403 && attempt == 0 {
                // The challenge ran out while a slow phone did the work: once more.
                attempt += 1
            }
        }
    }

    /// A sign-in waiting for approval. Kept only in memory: it holds the
    /// unlock key, and an approval lasts 10 minutes.
    struct PendingSignIn: Sendable {
        let server: String
        let username: String
        let device: NewDevice
        fileprivate let unlock: Data
        fileprivate let approval: Data
        let code: String
        let expiresAt: String
    }

    enum SignInProgress: Sendable {
        case done(AccountState)
        /// Show the code and wait for a signed-in device to approve (R12.5).
        case needsApproval(PendingSignIn)
    }

    /// Signs `device` in with the password, or with the recovery code if
    /// `recovery` (which needs no approval; the app then asks for a new password).
    ///
    /// - Throws: `AccountAPI.ServerError` 401 for a wrong username, password
    ///   or code; `WrongPassword` if the server's wrapped key doesn't open.
    @concurrent
    static func signIn(
        server: String, username: String, secret: String, recovery: Bool, device: NewDevice,
        iterations: Int = AccountCrypto.iterations
    ) async throws -> SignInProgress {
        let keys = recovery
            ? AccountCrypto.recoveryKeys(username: username, code: secret, iterations: iterations)
            : AccountCrypto.passwordKeys(username: username, password: secret, iterations: iterations)
        let answer = try await AccountAPI(server: server)
            .signIn(username: username, loginKey: keys.login, recovery: recovery, device: device.body)
        switch answer {
        case .done:
            return .done(try await open(server: server, username: username, device: device,
                                        unlock: keys.unlock, recovery: recovery, answer: answer))
        case let .needsApproval(approval, code, expiresAt):
            return .needsApproval(PendingSignIn(server: server, username: username, device: device,
                                                unlock: keys.unlock, approval: approval, code: code,
                                                expiresAt: expiresAt))
        }
    }

    /// Checks a sign-in waiting for approval: the account once approved, nil while waiting.
    ///
    /// - Throws: `AccountAPI.ServerError` 410 if it was declined or expired.
    @concurrent
    static func poll(_ pending: PendingSignIn) async throws -> AccountState? {
        guard let answer = try await AccountAPI(server: pending.server).waitForApproval(pending.approval)
        else { return nil }
        return try await open(server: pending.server, username: pending.username, device: pending.device,
                              unlock: pending.unlock, recovery: false, answer: answer)
    }

    private static func open(
        server: String, username: String, device: NewDevice, unlock: Data, recovery: Bool,
        answer: AccountAPI.SignInAnswer
    ) async throws -> AccountState {
        guard case let .done(accountID, wrappedKey, sealedKeyring, version) = answer else {
            throw AccountAPI.ConnectionError()
        }
        let accountKey: Data
        do {
            accountKey = recovery
                ? try AccountCrypto.unwrapByRecovery(unlock: unlock, wrapped: wrappedKey)
                : try AccountCrypto.unwrapByPassword(unlock: unlock, wrapped: wrappedKey)
        } catch {
            // The server took the login key, so this shouldn't happen; sign out again.
            try? await AccountAPI(server: server).signOut(key: deviceKey(device.secret))
            throw WrongPassword()
        }
        let keyring = try AccountCrypto.openKeyring(accountKey: accountKey, sealedKeyring)
        return state(server: server, username: username, accountID: accountID, device: device,
                     accountKey: accountKey, keyring: keyring, version: version)
    }

    private static func state(
        server: String, username: String, accountID: Data, device: NewDevice,
        accountKey: Data, keyring: Keyring, version: Int64
    ) -> AccountState {
        AccountState(
            server: server, username: username, accountID: GroupCrypto.b64(accountID),
            deviceID: device.id, deviceName: device.name, deviceSecret: device.secret,
            deviceSigningPrivate: device.signingPrivate, deviceSigningPublic: device.signingPublic,
            accountKey: accountKey, keyring: keyring, keyringVersion: version
        )
    }

    /// The keyring as the server has it now.
    @concurrent
    static func refreshKeyring(_ account: AccountState) async throws -> AccountState {
        let (sealed, version) = try await AccountAPI(server: account.server).keyring(key: account.key)
        if version == account.keyringVersion { return account }
        var account = account
        account.keyring = try AccountCrypto.openKeyring(accountKey: account.accountKey, sealed)
        account.keyringVersion = version
        return account
    }

    /// Changes the keyring with `change` and writes it back. If another
    /// device changed it first, applies `change` to the newer one instead,
    /// so neither change is lost.
    @concurrent
    static func updateKeyring(
        _ account: AccountState, change: @Sendable (Keyring) -> Keyring
    ) async throws -> AccountState {
        let api = AccountAPI(server: account.server)
        var current = account
        for _ in 0..<keyringRetries {
            let next = change(current.keyring)
            if next == current.keyring { return current }
            do {
                let sealed = try AccountCrypto.sealKeyring(accountKey: current.accountKey, next)
                current.keyringVersion = try await api.putKeyring(key: current.key, sealed: sealed,
                                                                  baseVersion: current.keyringVersion)
                current.keyring = next
                return current
            } catch let error as AccountAPI.ServerError where error.isConflict {
                current = try await refreshKeyring(current)
            }
        }
        throw AccountAPI.ServerError(status: 409, message: nil)
    }

    /// Changes the password. `proof` is the current password, or the
    /// recovery code if `recovery`. The account key stays the same, so the
    /// other devices stay signed in (R12.6).
    @concurrent
    static func changePassword(
        _ account: AccountState, proof: String, recovery: Bool, newPassword: String,
        iterations: Int = AccountCrypto.iterations
    ) async throws {
        let proofKeys = recovery
            ? AccountCrypto.recoveryKeys(username: account.username, code: proof, iterations: iterations)
            : AccountCrypto.passwordKeys(username: account.username, password: proof, iterations: iterations)
        let newKeys = AccountCrypto.passwordKeys(username: account.username, password: newPassword,
                                                 iterations: iterations)
        let wrapped = try AccountCrypto.wrapByPassword(unlock: newKeys.unlock, accountKey: account.accountKey)
        try await AccountAPI(server: account.server).changePassword(
            key: account.key, proof: proofKeys.login, recovery: recovery,
            newLoginKeyHash: newKeys.loginHash, wrappedByPassword: wrapped
        )
    }

    /// Replaces the recovery code with `newCode`, proven by the password.
    @concurrent
    static func changeRecoveryCode(
        _ account: AccountState, password: String, newCode: String, iterations: Int = AccountCrypto.iterations
    ) async throws {
        let passwordKeys = AccountCrypto.passwordKeys(username: account.username, password: password,
                                                      iterations: iterations)
        let recoveryKeys = AccountCrypto.recoveryKeys(username: account.username, code: newCode,
                                                      iterations: iterations)
        let wrapped = try AccountCrypto.wrapByRecovery(unlock: recoveryKeys.unlock, accountKey: account.accountKey)
        try await AccountAPI(server: account.server).changeRecovery(
            key: account.key, currentLoginKey: passwordKeys.login,
            recoveryKeyHash: recoveryKeys.loginHash, wrappedByRecovery: wrapped
        )
    }

    /// The login key for `password`, for the calls that ask for it again.
    @concurrent
    static func loginKey(
        _ account: AccountState, password: String, iterations: Int = AccountCrypto.iterations
    ) async -> Data {
        AccountCrypto.passwordKeys(username: account.username, password: password, iterations: iterations).login
    }
}
