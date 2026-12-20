//
//  AccountAPI.swift
//  Project iRockgel
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The server's account calls (docs/cloud-api.md: "Creating an account and
/// signing in", "The account", "Approvals"; SRS R12.9). Binary values are
/// base64url without padding; a device's key goes in `Authorization:
/// Bearer`. Nothing here is sent anywhere but `server`.
nonisolated struct AccountAPI: Sendable {
    /// The server's address, e.g. "https://rockgel.ej6612.dev", no final "/".
    let server: String
    var session: URLSession = .shared

    /// An answer other than the one expected.
    struct ServerError: Error, Equatable {
        let status: Int
        let message: String?

        var isUnauthorized: Bool { status == 401 }
        var isConflict: Bool { status == 409 }
    }

    /// The server couldn't be reached, or its answer couldn't be read.
    struct ConnectionError: Error {}

    // MARK: Bodies

    struct DeviceBody: Codable, Equatable {
        var id: String
        var keyHash: String
        var name: String
        var platform = "ios"
    }

    struct Challenge: Decodable {
        var challenge: String
        var bits: Int
    }

    private struct CreateBody: Encodable {
        var username: String
        var challenge: String
        var counter: String
        var loginKeyHash: String
        var recoveryKeyHash: String
        var wrappedByPassword: String
        var wrappedByRecovery: String
        var keyring: String
        var device: DeviceBody
    }

    private struct Created: Decodable {
        var accountId: String
        var keyringVersion: Int64?
    }

    private struct SignInBody: Encodable {
        var username: String
        var loginKey: String?
        var recoveryLoginKey: String?
        var device: DeviceBody
    }

    private struct SignedIn: Decodable {
        var accountId: String?
        var wrappedByPassword: String?
        var wrappedByRecovery: String?
        var keyring: String?
        var keyringVersion: Int64?
        var approval: String?
        var code: String?
        var expiresAt: String?
    }

    enum SignInAnswer {
        case done(accountID: Data, wrappedKey: Data, keyring: Data, keyringVersion: Int64)
        /// Show `code` and wait for a signed-in device to approve (SRS R12.5).
        case needsApproval(approval: Data, code: String, expiresAt: String)
    }

    struct Device: Decodable, Identifiable, Equatable {
        var id: String
        var name: String
        var platform: String?
        var signedInAt: String?
        var lastUsed: String?
        var current: Bool?
    }

    struct SignInRecord: Decodable, Equatable, Hashable {
        var at: String
        var ip: String?
        var via: String?
    }

    struct Account: Decodable, Equatable {
        var accountId: String
        var username: String
        var createdAt: String?
        var requireApproval: Bool?
        var devices: [Device]?
        var signIns: [SignInRecord]?
    }

    struct Approval: Decodable, Identifiable, Equatable {
        var id: String
        var kind: String?
        var name: String?
        var ip: String?
        var code: String
        var expiresAt: String?
    }

    private struct Approvals: Decodable { var approvals: [Approval]? }
    private struct KeyringBody: Decodable { var keyring: String; var keyringVersion: Int64 }
    private struct PutKeyringBody: Encodable { var keyring: String; var baseVersion: Int64 }
    private struct KeyringVersion: Decodable { var keyringVersion: Int64 }
    private struct PasswordBody: Encodable {
        var currentLoginKey: String?
        var recoveryLoginKey: String?
        var newLoginKeyHash: String
        var wrappedByPassword: String
    }
    private struct RecoveryBody: Encodable {
        var currentLoginKey: String
        var recoveryKeyHash: String
        var wrappedByRecovery: String
    }
    private struct SettingsBody: Encodable { var requireApproval: Bool; var currentLoginKey: String? }
    private struct NameBody: Encodable { var name: String }
    private struct ProofBody: Encodable { var currentLoginKey: String }
    private struct ApproveBody: Encodable { var approve: Bool }

    private func b(_ data: Data) -> String { GroupCrypto.b64(data) }

    private func unb(_ text: String?) throws -> Data {
        guard let text, let data = try? GroupCrypto.unb64(text) else { throw ConnectionError() }
        return data
    }

    // MARK: Creating an account and signing in

    func challenge() async throws -> Challenge {
        try decode(Challenge.self, from: await call("GET", "/v2/accounts/challenge"))
    }

    /// - Returns: the account id and keyring version.
    func createAccount(
        username: String, challenge: Data, counter: Data, loginKeyHash: Data, recoveryKeyHash: Data,
        wrappedByPassword: Data, wrappedByRecovery: Data, keyring: Data, device: DeviceBody
    ) async throws -> (Data, Int64) {
        let body = CreateBody(
            username: username, challenge: b(challenge), counter: b(counter),
            loginKeyHash: b(loginKeyHash), recoveryKeyHash: b(recoveryKeyHash),
            wrappedByPassword: b(wrappedByPassword), wrappedByRecovery: b(wrappedByRecovery),
            keyring: b(keyring), device: device
        )
        let created = try decode(Created.self, from: await call("POST", "/v2/accounts", body: body, expect: [201]))
        return (try unb(created.accountId), created.keyringVersion ?? 1)
    }

    func signIn(username: String, loginKey: Data, recovery: Bool, device: DeviceBody) async throws -> SignInAnswer {
        let body = SignInBody(
            username: username,
            loginKey: recovery ? nil : b(loginKey),
            recoveryLoginKey: recovery ? b(loginKey) : nil,
            device: device
        )
        let (status, data) = try await callWithStatus("POST", "/v2/sessions", body: body, expect: [201, 202])
        return try signInAnswer(status: status, data: data)
    }

    /// A sign-in waiting for approval: nil while it waits.
    ///
    /// - Throws: `ServerError` 410 if it was declined or expired.
    func waitForApproval(_ approval: Data) async throws -> SignInAnswer? {
        let (status, data) = try await callWithStatus("GET", "/v2/sessions/\(b(approval))", expect: [201, 202])
        return status == 202 ? nil : try signInAnswer(status: status, data: data)
    }

    private func signInAnswer(status: Int, data: Data) throws -> SignInAnswer {
        let answer = try decode(SignedIn.self, from: data)
        if status == 202 {
            return .needsApproval(approval: try unb(answer.approval), code: answer.code ?? "",
                                  expiresAt: answer.expiresAt ?? "")
        }
        return .done(
            accountID: try unb(answer.accountId),
            wrappedKey: try unb(answer.wrappedByPassword ?? answer.wrappedByRecovery),
            keyring: try unb(answer.keyring),
            keyringVersion: answer.keyringVersion ?? 1
        )
    }

    /// Signs this device out: its key stops working at once.
    func signOut(key: Data) async throws {
        _ = try await call("DELETE", "/v2/sessions/self", key: key, expect: [204])
    }

    // MARK: The account

    func account(key: Data) async throws -> Account {
        try decode(Account.self, from: await call("GET", "/v2/account", key: key))
    }

    func keyring(key: Data) async throws -> (Data, Int64) {
        let body = try decode(KeyringBody.self, from: await call("GET", "/v2/account/keyring", key: key))
        return (try unb(body.keyring), body.keyringVersion)
    }

    /// - Throws: `ServerError` 409 if `baseVersion` isn't the current one.
    func putKeyring(key: Data, sealed: Data, baseVersion: Int64) async throws -> Int64 {
        let body = PutKeyringBody(keyring: b(sealed), baseVersion: baseVersion)
        return try decode(KeyringVersion.self, from: await call("PUT", "/v2/account/keyring", key: key, body: body))
            .keyringVersion
    }

    func changePassword(key: Data, proof: Data, recovery: Bool, newLoginKeyHash: Data, wrappedByPassword: Data) async throws {
        let body = PasswordBody(
            currentLoginKey: recovery ? nil : b(proof),
            recoveryLoginKey: recovery ? b(proof) : nil,
            newLoginKeyHash: b(newLoginKeyHash),
            wrappedByPassword: b(wrappedByPassword)
        )
        _ = try await call("PUT", "/v2/account/password", key: key, body: body, expect: [204])
    }

    func changeRecovery(key: Data, currentLoginKey: Data, recoveryKeyHash: Data, wrappedByRecovery: Data) async throws {
        let body = RecoveryBody(currentLoginKey: b(currentLoginKey), recoveryKeyHash: b(recoveryKeyHash),
                                wrappedByRecovery: b(wrappedByRecovery))
        _ = try await call("PUT", "/v2/account/recovery", key: key, body: body, expect: [204])
    }

    func setRequireApproval(key: Data, on: Bool, currentLoginKey: Data?) async throws {
        let body = SettingsBody(requireApproval: on, currentLoginKey: currentLoginKey.map(b))
        _ = try await call("PUT", "/v2/account/settings", key: key, body: body, expect: [204])
    }

    func renameDevice(key: Data, name: String) async throws {
        _ = try await call("PUT", "/v2/account/devices/self", key: key, body: NameBody(name: name), expect: [204])
    }

    func signOutDevice(key: Data, deviceID: String, currentLoginKey: Data) async throws {
        _ = try await call("DELETE", "/v2/account/devices/\(deviceID)", key: key,
                           body: ProofBody(currentLoginKey: b(currentLoginKey)), expect: [204])
    }

    func deleteAccount(key: Data, currentLoginKey: Data) async throws {
        _ = try await call("DELETE", "/v2/account", key: key,
                           body: ProofBody(currentLoginKey: b(currentLoginKey)), expect: [204])
    }

    // MARK: Approvals (SRS R12.5)

    func approvals(key: Data) async throws -> [Approval] {
        try decode(Approvals.self, from: await call("GET", "/v2/account/approvals", key: key)).approvals ?? []
    }

    func answerApproval(key: Data, id: String, approve: Bool) async throws {
        _ = try await call("POST", "/v2/account/approvals/\(id)", key: key,
                           body: ApproveBody(approve: approve), expect: [204])
    }

    // MARK: Calls

    private struct NoBody: Encodable {}
    private struct ErrorBody: Decodable { var error: String? }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw ConnectionError()
        }
    }

    private func call(
        _ method: String, _ path: String, key: Data? = nil, expect: Set<Int> = [200]
    ) async throws -> Data {
        try await callWithStatus(method, path, key: key, body: Optional<NoBody>.none, expect: expect).1
    }

    private func call<Body: Encodable>(
        _ method: String, _ path: String, key: Data? = nil, body: Body, expect: Set<Int> = [200]
    ) async throws -> Data {
        try await callWithStatus(method, path, key: key, body: body, expect: expect).1
    }

    private func callWithStatus(
        _ method: String, _ path: String, key: Data? = nil, expect: Set<Int>
    ) async throws -> (Int, Data) {
        try await callWithStatus(method, path, key: key, body: Optional<NoBody>.none, expect: expect)
    }

    private func callWithStatus<Body: Encodable>(
        _ method: String, _ path: String, key: Data? = nil, body: Body?, expect: Set<Int>
    ) async throws -> (Int, Data) {
        guard let url = URL(string: server + path) else { throw ConnectionError() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let key {
            request.setValue("Bearer \(b(key))", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ConnectionError()
        }
        guard let http = response as? HTTPURLResponse else { throw ConnectionError() }
        guard expect.contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw ServerError(status: http.statusCode, message: message)
        }
        return (http.statusCode, data)
    }
}
