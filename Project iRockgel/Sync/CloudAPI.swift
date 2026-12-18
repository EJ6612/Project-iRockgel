//
//  CloudAPI.swift
//  Project iRockgel
//

import Foundation

/// The Rockgel server's API, version 2 (docs/cloud-api.md in the server
/// repository; SRS R11.8, R12): accounts, mailboxes, invites and the team
/// cloud. Every call is one HTTPS request.
///
/// `key` is always a device key ("Device keys"): an account device's, or a
/// viewer's.
nonisolated struct CloudAPI {
    /// The API version this app speaks.
    static let apiVersion = 2
    static let service = "rockgel-server"
    /// The server refuses a larger team cloud (SRS R11.8d).
    static let maxCloudBytes = 32 * 1024 * 1024
    private static let maxResponseBytes = 8 * 1024 * 1024
    // A transfer of the team cloud may take up to 15 minutes (docs/cloud-api.md).
    private static let cloudTimeout: TimeInterval = 15 * 60
    private static let cloudVersionHeader = "Rockgel-Cloud-Version"
    private static let cloudBaseHeader = "Rockgel-Cloud-Base"
    private static let cloudEpochHeader = "Rockgel-Cloud-Epoch"
    private static let restoreFromHeader = "Rockgel-Restore-From"
    private static let noCloudYet = "no team cloud yet"
    private static let rateLimitRetries = 2

    /// The server's address, e.g. https://rockgel.ej6612.dev, with no final "/".
    let server: String

    init(_ server: String) {
        self.server = server
    }

    // MARK: Info

    struct Info: Decodable, Equatable, Sendable {
        var service = ""
        var apiVersion = 0
        var serverVersion = ""
        var portal: String?
        var privacyPolicy: String?
        var termsOfUse: String?

        private enum CodingKeys: String, CodingKey { case service, apiVersion, serverVersion, portal, privacyPolicy, termsOfUse }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            service = try c.decodeIfPresent(String.self, forKey: .service) ?? ""
            apiVersion = try c.decodeIfPresent(Int.self, forKey: .apiVersion) ?? 0
            serverVersion = try c.decodeIfPresent(String.self, forKey: .serverVersion) ?? ""
            portal = try c.decodeIfPresent(String.self, forKey: .portal)
            privacyPolicy = try c.decodeIfPresent(String.self, forKey: .privacyPolicy)
            termsOfUse = try c.decodeIfPresent(String.self, forKey: .termsOfUse)
        }
    }

    /// The server's description; check it before saving an address (SRS R11.11b).
    func info() async throws -> Info {
        try await call("GET", "/v2/info").json(Info.self)
    }

    // MARK: Accounts (SRS R12)

    struct Challenge: Decodable, Sendable {
        var challenge: String
        var bits: Int
    }

    /// A device as it signs in: its id, SHA-256 of its device key, a name and the platform.
    struct DeviceBody: Codable, Equatable, Sendable {
        var id: String
        var keyHash: String
        var name: String
        var platform = "ios"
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

    private struct CreatedBody: Decodable {
        var accountId: String
        var keyringVersion: Int64?
    }

    private struct SignInBody: Encodable {
        var username: String
        var loginKey: String?
        var recoveryLoginKey: String?
        var device: DeviceBody
    }

    private struct SignedInBody: Decodable {
        var accountId: String?
        var wrappedByPassword: String?
        var wrappedByRecovery: String?
        var keyring: String?
        var keyringVersion: Int64?
        var approval: String?
        var code: String?
        var expiresAt: String?
    }

    /// What signing in gives back.
    enum SignIn: Sendable {
        /// Signed in: `wrappedKey` is the account key wrapped by the password,
        /// or by the recovery code if that was used.
        case done(accountID: Data, wrappedKey: Data, keyring: Data, keyringVersion: Int64)
        /// Waiting for a signed-in device to approve (SRS R12.5): show `code`,
        /// then poll with `approval`.
        case needsApproval(approval: Data, code: String, expiresAt: String)
    }

    func challenge() async throws -> Challenge {
        try await call("GET", "/v2/accounts/challenge").json(Challenge.self)
    }

    /// Creates an account with `device` as its first device.
    ///
    /// - Returns: the account id and keyring version.
    func createAccount(
        username: String, challenge: Data, counter: Data, loginKeyHash: Data, recoveryKeyHash: Data,
        wrappedByPassword: Data, wrappedByRecovery: Data, keyring: Data, device: DeviceBody
    ) async throws -> (accountID: Data, keyringVersion: Int64) {
        let body = CreateBody(
            username: username, challenge: b(challenge), counter: b(counter), loginKeyHash: b(loginKeyHash),
            recoveryKeyHash: b(recoveryKeyHash), wrappedByPassword: b(wrappedByPassword),
            wrappedByRecovery: b(wrappedByRecovery), keyring: b(keyring), device: device
        )
        let created = try await call("POST", "/v2/accounts", body: try json(body)).json(CreatedBody.self)
        return (try unb(created.accountId), created.keyringVersion ?? 1)
    }

    /// Signs `device` in with the password's login key, or the recovery code's (`recovery`).
    func signIn(username: String, loginKey: Data, recovery: Bool, device: DeviceBody) async throws -> SignIn {
        let body = SignInBody(
            username: username,
            loginKey: recovery ? nil : b(loginKey),
            recoveryLoginKey: recovery ? b(loginKey) : nil,
            device: device
        )
        return try signInAnswer(await call("POST", "/v2/sessions", body: try json(body)))
    }

    /// Checks a sign-in waiting for approval: nil while waiting.
    ///
    /// - Throws: `ServerError` 410 if it was declined or expired.
    func waitForApproval(_ approval: Data) async throws -> SignIn? {
        let response = try await call("GET", "/v2/sessions/\(b(approval))")
        if response.status == 202 {
            return nil
        }
        let answer = try signInAnswer(response)
        if case .done = answer {
            return answer
        }
        return nil
    }

    private func signInAnswer(_ response: Response) throws -> SignIn {
        let body = try response.json(SignedInBody.self)
        if response.status == 202, let approval = body.approval {
            return .needsApproval(approval: try unb(approval), code: body.code ?? "", expiresAt: body.expiresAt ?? "")
        }
        guard let wrapped = body.wrappedByPassword ?? body.wrappedByRecovery,
              let accountID = body.accountId, let keyring = body.keyring
        else { throw UnreadableAnswer() }
        return .done(
            accountID: try unb(accountID), wrappedKey: try unb(wrapped),
            keyring: try unb(keyring), keyringVersion: body.keyringVersion ?? 0
        )
    }

    /// Signs this device out: its key stops working at once.
    func signOut(key: Data) async throws {
        _ = try await call("DELETE", "/v2/sessions/self", key: key)
    }

    struct AccountDevice: Decodable, Equatable, Sendable, Identifiable {
        var id: String
        var name = ""
        var platform = ""
        var signedInAt = ""
        var lastUsed = ""
        var current = false

        private enum CodingKeys: String, CodingKey { case id, name, platform, signedInAt, lastUsed, current }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? ""
            signedInAt = try c.decodeIfPresent(String.self, forKey: .signedInAt) ?? ""
            lastUsed = try c.decodeIfPresent(String.self, forKey: .lastUsed) ?? ""
            current = try c.decodeIfPresent(Bool.self, forKey: .current) ?? false
        }
    }

    struct SignInRecord: Decodable, Equatable, Sendable {
        var at: String?
        var ip: String?
        var via: String?
    }

    struct Account: Decodable, Equatable, Sendable {
        var accountId = ""
        var username = ""
        var createdAt = ""
        var requireApproval = false
        var devices: [AccountDevice] = []
        var signIns: [SignInRecord] = []

        private enum CodingKeys: String, CodingKey { case accountId, username, createdAt, requireApproval, devices, signIns }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            accountId = try c.decodeIfPresent(String.self, forKey: .accountId) ?? ""
            username = try c.decodeIfPresent(String.self, forKey: .username) ?? ""
            createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
            requireApproval = try c.decodeIfPresent(Bool.self, forKey: .requireApproval) ?? false
            devices = try c.decodeIfPresent([AccountDevice].self, forKey: .devices) ?? []
            signIns = try c.decodeIfPresent([SignInRecord].self, forKey: .signIns) ?? []
        }
    }

    func account(key: Data) async throws -> Account {
        try await call("GET", "/v2/account", key: key).json(Account.self)
    }

    private struct KeyringBody: Decodable {
        var keyring: String
        var keyringVersion: Int64?
    }

    private struct PutKeyringBody: Encodable {
        var keyring: String
        var baseVersion: Int64
    }

    private struct KeyringVersionBody: Decodable {
        var keyringVersion: Int64?
    }

    /// The sealed keyring and its version.
    func keyring(key: Data) async throws -> (sealed: Data, version: Int64) {
        let body = try await call("GET", "/v2/account/keyring", key: key).json(KeyringBody.self)
        return (try unb(body.keyring), body.keyringVersion ?? 0)
    }

    /// Replaces the keyring, if it is still at `baseVersion`.
    ///
    /// - Returns: the new version.
    /// - Throws: `ServerError` 409 if another device changed it first.
    func putKeyring(key: Data, sealed: Data, baseVersion: Int64) async throws -> Int64 {
        let body = try json(PutKeyringBody(keyring: b(sealed), baseVersion: baseVersion))
        return try await call("PUT", "/v2/account/keyring", key: key, body: body).json(KeyringVersionBody.self).keyringVersion ?? 0
    }

    private struct PasswordBody: Encodable {
        var currentLoginKey: String?
        var recoveryLoginKey: String?
        var newLoginKeyHash: String
        var wrappedByPassword: String
    }

    /// Changes the password, proven by the current password's login key or
    /// the recovery code's (`recovery`).
    func changePassword(key: Data, proof: Data, recovery: Bool, newLoginKeyHash: Data, wrappedByPassword: Data) async throws {
        let body = PasswordBody(
            currentLoginKey: recovery ? nil : b(proof),
            recoveryLoginKey: recovery ? b(proof) : nil,
            newLoginKeyHash: b(newLoginKeyHash),
            wrappedByPassword: b(wrappedByPassword)
        )
        _ = try await call("PUT", "/v2/account/password", key: key, body: try json(body))
    }

    private struct RecoveryBody: Encodable {
        var currentLoginKey: String
        var recoveryKeyHash: String
        var wrappedByRecovery: String
    }

    func changeRecovery(key: Data, currentLoginKey: Data, recoveryKeyHash: Data, wrappedByRecovery: Data) async throws {
        let body = RecoveryBody(
            currentLoginKey: b(currentLoginKey), recoveryKeyHash: b(recoveryKeyHash), wrappedByRecovery: b(wrappedByRecovery)
        )
        _ = try await call("PUT", "/v2/account/recovery", key: key, body: try json(body))
    }

    private struct SettingsBody: Encodable {
        var requireApproval: Bool
        var currentLoginKey: String?
    }

    /// Turning approval off needs `currentLoginKey`; turning it on doesn't.
    func setRequireApproval(key: Data, on: Bool, currentLoginKey: Data?) async throws {
        let body = SettingsBody(requireApproval: on, currentLoginKey: currentLoginKey.map(b))
        _ = try await call("PUT", "/v2/account/settings", key: key, body: try json(body))
    }

    private struct NameBody: Encodable {
        var name: String
    }

    func renameDevice(key: Data, name: String) async throws {
        _ = try await call("PUT", "/v2/account/devices/self", key: key, body: try json(NameBody(name: name)))
    }

    private struct ProofBody: Encodable {
        var currentLoginKey: String
    }

    /// Signs out another device of the account (SRS R12.4e).
    func signOutDevice(key: Data, deviceID: String, currentLoginKey: Data) async throws {
        let body = try json(ProofBody(currentLoginKey: b(currentLoginKey)))
        _ = try await call("DELETE", "/v2/account/devices/\(pathPart(deviceID))", key: key, body: body)
    }

    /// Deletes the account at once, with everything it has on the server (SRS R12.7).
    func deleteAccount(key: Data, currentLoginKey: Data) async throws {
        _ = try await call("DELETE", "/v2/account", key: key, body: try json(ProofBody(currentLoginKey: b(currentLoginKey))))
    }

    struct Approval: Decodable, Equatable, Sendable, Identifiable {
        var id: String
        var kind = "device"
        var name = ""
        var ip = ""
        var code = ""

        private enum CodingKeys: String, CodingKey { case id, kind, name, ip, code }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? "device"
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
            ip = try c.decodeIfPresent(String.self, forKey: .ip) ?? ""
            code = try c.decodeIfPresent(String.self, forKey: .code) ?? ""
        }
    }

    private struct ApprovalList: Decodable {
        var approvals: [Approval]?
    }

    private struct ApproveBody: Encodable {
        var approve: Bool
    }

    /// Sign-ins waiting for this account's approval (SRS R12.5).
    func approvals(key: Data) async throws -> [Approval] {
        try await call("GET", "/v2/account/approvals", key: key).json(ApprovalList.self).approvals ?? []
    }

    func answerApproval(key: Data, id: String, approve: Bool) async throws {
        let body = try json(ApproveBody(approve: approve))
        _ = try await call("POST", "/v2/account/approvals/\(pathPart(id))", key: key, body: body)
    }

    // MARK: Mailboxes

    private struct KindBody: Encodable { var kind: String }
    private struct RoleBody: Encodable { var role: String }
    private struct SeqBody: Decodable { var seq: Int64? }
    private struct AckedBody: Decodable { var ackedSeq: Int64? }
    private struct AckBody: Encodable { var reader: String; var upTo: Int64 }
    private struct ReaderFor: Encodable { var accountId: String?; var deviceId: String?; var keyHash: String? }

    /// Creates a mailbox of `kind` ("group", "vendor" or "inbox") owned by the
    /// caller. Already owning it is fine.
    func createMailbox(key: Data, mailbox: Data, kind: String) async throws {
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))", key: key, body: try json(KindBody(kind: kind)))
    }

    func deleteMailbox(key: Data, mailbox: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))", key: key)
    }

    /// Gives an account a role on `mailbox` (owner only).
    func grantAccount(key: Data, mailbox: Data, accountID: String, role: String) async throws {
        let body = try json(RoleBody(role: role))
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/grants/accounts/\(pathPart(accountID))", key: key, body: body)
    }

    func revokeAccount(key: Data, mailbox: Data, accountID: String) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/grants/accounts/\(pathPart(accountID))", key: key)
    }

    /// Gives the key whose SHA-256 is `keyHash` a role on `mailbox` (owner only).
    func grantKey(key: Data, mailbox: Data, keyHash: Data, role: String) async throws {
        let body = try json(RoleBody(role: role))
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/grants/keys/\(b(keyHash))", key: key, body: body)
    }

    func revokeKey(key: Data, mailbox: Data, keyHash: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/grants/keys/\(b(keyHash))", key: key)
    }

    struct MemberAccount: Decodable, Equatable, Sendable {
        var accountId: String
        var username: String?
        var role: String?
        var devices: [String]?
    }

    struct MemberKey: Decodable, Equatable, Sendable {
        var keyHash: String
        var role: String?
    }

    /// Who may use a mailbox, as the server knows it.
    struct Members: Decodable, Equatable, Sendable {
        var accounts: [MemberAccount]?
        var keys: [MemberKey]?
    }

    func members(key: Data, mailbox: Data) async throws -> Members {
        try await call("GET", "/v2/mailboxes/\(b(mailbox))/members", key: key).json(Members.self)
    }

    /// Registers a reader id; returns the last sequence number it is treated
    /// as having. With no `forAccount` or `forKeyHash`, the reader is this
    /// device's; an owner can register one for another member's device.
    func addReader(
        key: Data, mailbox: Data, reader: Data,
        forAccount: String? = nil, forDevice: String? = nil, forKeyHash: Data? = nil
    ) async throws -> Int64 {
        var body: Body?
        if let forAccount {
            body = try json(ReaderFor(accountId: forAccount, deviceId: forDevice, keyHash: nil))
        } else if let forKeyHash {
            body = try json(ReaderFor(accountId: nil, deviceId: nil, keyHash: b(forKeyHash)))
        }
        return try await call("PUT", "/v2/mailboxes/\(b(mailbox))/readers/\(b(reader))", key: key, body: body)
            .json(AckedBody.self).ackedSeq ?? 0
    }

    func removeReader(key: Data, mailbox: Data, reader: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/readers/\(b(reader))", key: key)
    }

    /// Sends one encrypted message; returns its sequence number.
    @discardableResult
    func send(key: Data, mailbox: Data, body: Data) async throws -> Int64 {
        try await call("POST", "/v2/mailboxes/\(b(mailbox))/messages", key: key, body: Body(bytes: body, contentType: octet))
            .json(SeqBody.self).seq ?? 0
    }

    struct Message: Sendable {
        let seq: Int64
        let body: Data
    }

    /// A page of messages; `more` if further ones are waiting.
    struct Page: Sendable {
        let messages: [Message]
        let more: Bool
    }

    private struct MessageBody: Decodable { var seq: Int64; var body: String }
    private struct MessageList: Decodable { var messages: [MessageBody]?; var more: Bool? }

    /// Messages after `after`, oldest first.
    func fetch(key: Data, mailbox: Data, after: Int64, limit: Int = 100) async throws -> Page {
        let list = try await call("GET", "/v2/mailboxes/\(b(mailbox))/messages?after=\(after)&limit=\(limit)", key: key)
            .json(MessageList.self)
        let messages = try (list.messages ?? []).map { Message(seq: $0.seq, body: try unb($0.body)) }
        return Page(messages: messages, more: list.more ?? false)
    }

    /// Records that `reader` has every message up to `upTo`.
    func ack(key: Data, mailbox: Data, reader: Data, upTo: Int64) async throws {
        _ = try await call("POST", "/v2/mailboxes/\(b(mailbox))/ack", key: key, body: try json(AckBody(reader: b(reader), upTo: upTo)))
    }

    // MARK: Invites

    private struct TokenBody: Encodable { var token: String }
    private struct ExpiresBody: Decodable { var expiresAt: String? }
    private struct StateBody: Decodable { var state: String? }
    private struct InviteStatusBody: Decodable { var state: String; var joinRequest: String? }

    /// The inviter's view of an invite: "open", "requested" or "approved", and the join request if any.
    struct InviteStatus: Sendable {
        let state: String
        let joinRequest: Data?
    }

    /// What a joiner waiting for the inviter gets.
    enum InviteAnswer: Sendable {
        /// Still waiting: "open" or "requested".
        case waiting(String)
        /// The sealed welcome.
        case approved(Data)
    }

    /// Opens an invite for 72 hours (account device keys only); returns when it expires (ISO 8601).
    func createInvite(key: Data, token: Data) async throws -> String {
        try await call("POST", "/v2/invites", key: key, body: try json(TokenBody(token: b(token)))).json(ExpiresBody.self).expiresAt ?? ""
    }

    /// The joiner's encrypted join request. Repeating the same bytes is safe.
    func requestInvite(token: Data, request: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/request", body: Body(bytes: request, contentType: octet))
    }

    func inviteStatus(key: Data, token: Data) async throws -> InviteStatus {
        let status = try await call("GET", "/v2/invites/\(b(token))", key: key).json(InviteStatusBody.self)
        return InviteStatus(state: status.state, joinRequest: try status.joinRequest.map(unb))
    }

    /// Stores the sealed welcome. Repeating the same bytes is safe.
    func approveInvite(key: Data, token: Data, welcome: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/approve", key: key, body: Body(bytes: welcome, contentType: octet))
    }

    func declineInvite(key: Data, token: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/decline", key: key)
    }

    func cancelInvite(key: Data, token: Data) async throws {
        _ = try await call("DELETE", "/v2/invites/\(b(token))", key: key)
    }

    /// The joiner checks for the answer.
    func inviteResponse(token: Data) async throws -> InviteAnswer {
        let response = try await call("GET", "/v2/invites/\(b(token))/response")
        if response.status == 200 {
            return .approved(response.body)
        }
        return .waiting(try response.json(StateBody.self).state ?? "")
    }

    /// The joiner has stored the welcome: the invite is used and deleted.
    func confirmResponse(token: Data) async throws {
        _ = try await call("DELETE", "/v2/invites/\(b(token))/response")
    }

    // MARK: Team cloud (SRS R11.7)

    /// The team cloud as the server has it: the encrypted copy, its version
    /// and the epoch it is encrypted for.
    struct CloudCopy: Sendable {
        var body: Data
        var version: Int64
        var epoch: Int
    }

    /// One daily backup of a team cloud (R11.7e): the UTC day it shows the
    /// end of, e.g. "2026-12-17".
    struct CloudBackup: Decodable, Equatable, Sendable, Identifiable {
        var id: String
        var day = ""
        var version: Int64 = 0
        var epoch = 0
        var sizeBytes: Int64 = 0

        init(id: String, day: String, version: Int64, epoch: Int, sizeBytes: Int64) {
            self.id = id
            self.day = day
            self.version = version
            self.epoch = epoch
            self.sizeBytes = sizeBytes
        }

        private enum CodingKeys: String, CodingKey { case id, day, version, epoch, sizeBytes }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            day = try c.decodeIfPresent(String.self, forKey: .day) ?? ""
            version = try c.decodeIfPresent(Int64.self, forKey: .version) ?? 0
            epoch = try c.decodeIfPresent(Int.self, forKey: .epoch) ?? 0
            sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes) ?? 0
        }
    }

    private struct CloudBackupList: Decodable { var backups: [CloudBackup]? }
    private struct CloudSaved: Decodable { var version: Int64? }
    private struct MoveBody: Encodable { var from: String }

    /// The group mailbox's team cloud, or nil if nobody has uploaded one yet.
    /// Partners, the coordinator and viewers can read it.
    func getCloud(key: Data, mailbox: Data) async throws -> CloudCopy? {
        let response: Response
        do {
            response = try await call(
                "GET", "/v2/mailboxes/\(b(mailbox))/cloud", key: key, headers: ["Accept": octet],
                timeout: Self.cloudTimeout, maxBytes: Self.maxCloudBytes
            )
        } catch let error as ServerError where error.status == 404 && error.error == Self.noCloudYet {
            return nil
        }
        return try response.cloudCopy()
    }

    /// Replaces the team cloud with `body`, encrypted for `epoch`, if the
    /// server's copy is still version `base` (0 if there is none yet).
    ///
    /// - Returns: the new version.
    /// - Throws: `ServerError` 409 if the copy changed since `base`: read it, merge and try again.
    func putCloud(key: Data, mailbox: Data, body: Data, base: Int64, epoch: Int) async throws -> Int64 {
        try await call(
            "PUT", "/v2/mailboxes/\(b(mailbox))/cloud", key: key, body: Body(bytes: body, contentType: octet),
            headers: [Self.cloudBaseHeader: String(base), Self.cloudEpochHeader: String(epoch)],
            timeout: Self.cloudTimeout
        ).json(CloudSaved.self).version ?? 0
    }

    /// The team cloud's daily backups, newest first (R11.7f).
    func listCloudBackups(key: Data, mailbox: Data) async throws -> [CloudBackup] {
        try await call("GET", "/v2/mailboxes/\(b(mailbox))/cloud/backups", key: key).json(CloudBackupList.self).backups ?? []
    }

    /// Downloads one backup, still encrypted for the epoch it was made in.
    func downloadCloudBackup(key: Data, mailbox: Data, id: String) async throws -> CloudCopy {
        try await call(
            "GET", "/v2/mailboxes/\(b(mailbox))/cloud/backups/\(pathPart(id))", key: key, headers: ["Accept": octet],
            timeout: Self.cloudTimeout, maxBytes: Self.maxCloudBytes
        ).cloudCopy()
    }

    /// A partner restores backup `from`: `body` is the restored plan,
    /// encrypted for the current `epoch` (R11.7f). Only owners (partners) may.
    ///
    /// - Returns: the new version.
    func restoreCloud(key: Data, mailbox: Data, body: Data, base: Int64, epoch: Int, from: String) async throws -> Int64 {
        try await call(
            "POST", "/v2/mailboxes/\(b(mailbox))/cloud/restore", key: key, body: Body(bytes: body, contentType: octet),
            headers: [
                Self.cloudBaseHeader: String(base), Self.cloudEpochHeader: String(epoch), Self.restoreFromHeader: from,
            ],
            timeout: Self.cloudTimeout
        ).json(CloudSaved.self).version ?? 0
    }

    /// Moves the backups of the old group mailbox `from` to `mailbox`, after
    /// the group secret was replaced (R11.7d). The caller's account must own both.
    func moveCloud(key: Data, mailbox: Data, from: Data) async throws {
        _ = try await call("POST", "/v2/mailboxes/\(b(mailbox))/cloud/move", key: key, body: try json(MoveBody(from: b(from))))
    }

    // MARK: HTTP

    private let octet = "application/octet-stream"

    private struct Body {
        let bytes: Data
        let contentType: String
    }

    private struct Response {
        let status: Int
        let body: Data
        /// The answer's headers, with lowercase names.
        var headers: [String: String] = [:]

        func cloudCopy() throws -> CloudCopy {
            guard let version = headers[CloudAPI.cloudVersionHeader.lowercased()].flatMap({ Int64($0) }),
                  let epoch = headers[CloudAPI.cloudEpochHeader.lowercased()].flatMap({ Int64($0) }),
                  (1...0xFFFF_FFFF).contains(epoch)
            else { throw UnreadableAnswer() }
            return CloudCopy(body: body, version: version, epoch: Int(epoch))
        }

        func json<T: Decodable>(_ type: T.Type) throws -> T {
            do {
                return try JSONDecoder().decode(type, from: body)
            } catch {
                throw UnreadableAnswer()
            }
        }
    }

    private struct ErrorBody: Decodable { var error: String? }

    private func json<T: Encodable>(_ value: T) throws -> Body {
        Body(bytes: try GroupJSON.encode(value), contentType: "application/json")
    }

    private func b(_ data: Data) -> String {
        GroupCrypto.b64(data)
    }

    private func unb(_ text: String) throws -> Data {
        do {
            return try GroupCrypto.unb64(text)
        } catch {
            throw UnreadableAnswer()
        }
    }

    // An id from the server, kept to the characters a path allows.
    private func pathPart(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-_.~"))) ?? id
    }

    /// Makes one request. A 2xx answer is returned; anything else throws
    /// `ServerError`, and no answer at all a `URLError`.
    ///
    /// The server allows each key 60 requests a minute, counted in whole
    /// minutes (SRS R11.8d). A refused request did nothing, so it is sent
    /// again once the next minute starts, up to twice. Calls with no key
    /// (signing in, joining) are reported at once.
    private func call(
        _ method: String, _ path: String, key: Data? = nil, body: Body? = nil,
        headers: [String: String] = [:], timeout: TimeInterval = 60, maxBytes: Int = CloudAPI.maxResponseBytes
    ) async throws -> Response {
        var attempt = 0
        while true {
            do {
                return try await callOnce(method, path, key: key, body: body, headers: headers, timeout: timeout, maxBytes: maxBytes)
            } catch let error as ServerError where error.status == 429 && key != nil && attempt < Self.rateLimitRetries {
                attempt += 1
                let now = Date.now.timeIntervalSince1970
                let wait = 60 - now.truncatingRemainder(dividingBy: 60) + 2
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func callOnce(
        _ method: String, _ path: String, key: Data?, body: Body?,
        headers: [String: String], timeout: TimeInterval, maxBytes: Int
    ) async throws -> Response {
        guard let url = URL(string: server + path) else { throw URLError(.badURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers {
            request.setValue(value, forHTTPHeaderField: name)
        }
        if let key {
            request.setValue("Bearer \(b(key))", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue(body.contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body.bytes
        }
        let (data, response) = try await CloudSession.shared.data(for: request, delegate: CloudSession.noRedirects)
        guard let http = response as? HTTPURLResponse else { throw UnreadableAnswer() }
        guard data.count <= maxBytes else { throw UnreadableAnswer() }
        guard (200...299).contains(http.statusCode) else {
            let error = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            throw ServerError(status: http.statusCode, error: error)
        }
        var headers: [String: String] = [:]
        for (name, value) in http.allHeaderFields {
            if let name = name as? String, let value = value as? String {
                headers[name.lowercased()] = value
            }
        }
        return Response(status: http.statusCode, body: data, headers: headers)
    }
}

/// The one URL session the server calls use: no cache, no cookies, and
/// redirects aren't followed (a server that moved is checked again, R11.11b).
nonisolated enum CloudSession {
    static let shared: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static let noRedirects = NoRedirects()

    final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        // The completion-handler form, not the `async` one: the Swift 6.4
        // compiler crashes generating the Objective-C thunk for the async form.
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}

/// The server answered with an error status (docs/cloud-api.md): e.g. 401
/// for a key it doesn't know, 410 for an invite that is gone.
nonisolated struct ServerError: Error, Equatable {
    let status: Int
    /// The server's description of the error, from the answer's `{"error": …}`.
    var error: String? = nil

    init(status: Int, error: String? = nil) {
        self.status = status
        self.error = error
    }

    var isConflict: Bool { status == 409 }
    var isGone: Bool { status == 410 }
    var isUnauthorized: Bool { status == 401 }
    var isTooManyRequests: Bool { status == 429 }
}

/// The server answered, but not as the API describes: e.g. a web page that
/// isn't a Rockgel server.
nonisolated struct UnreadableAnswer: Error {}
