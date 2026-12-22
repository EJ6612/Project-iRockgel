//
//  GroupAPI.swift
//  Project iRockgel
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The server's mailbox, invite and team cloud calls (docs/cloud-api.md;
/// SRS R11.8). Binary values are base64url without padding; a device key
/// goes in `Authorization: Bearer`. Errors are `AccountAPI.ServerError` and
/// `AccountAPI.ConnectionError`, as for the account calls.
nonisolated struct GroupAPI: Sendable {
    let server: String
    var session: URLSession = .shared

    typealias ServerError = AccountAPI.ServerError
    typealias ConnectionError = AccountAPI.ConnectionError

    struct Message: Sendable { let seq: Int64; let body: Data }
    struct Page: Sendable { let messages: [Message]; let more: Bool }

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

    struct Members: Decodable, Equatable, Sendable {
        var accounts: [MemberAccount]?
        var keys: [MemberKey]?
    }

    struct InviteStatus: Sendable {
        let state: String
        let joinRequest: Data?
    }

    enum InviteAnswer: Sendable {
        case waiting(String)
        case approved(Data)
    }

    /// The team cloud as the server has it.
    struct CloudCopy: Sendable {
        let body: Data
        let version: Int64
        let epoch: Int
    }

    /// One daily backup of a team cloud (SRS R11.7e).
    struct CloudBackup: Decodable, Equatable, Identifiable, Sendable {
        var id: String
        var day: String?
        var version: Int64?
        var epoch: Int?
        var sizeBytes: Int64?
    }

    // MARK: Mailboxes

    /// Creates a mailbox of `kind` ("group", "vendor" or "inbox") owned by the caller.
    func createMailbox(key: Data, _ mailbox: Data, kind: String) async throws {
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))", key: key, json: ["kind": kind])
    }

    func deleteMailbox(key: Data, _ mailbox: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))", key: key)
    }

    func grantAccount(key: Data, _ mailbox: Data, accountID: String, role: String) async throws {
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/grants/accounts/\(accountID)", key: key,
                           json: ["role": role])
    }

    func revokeAccount(key: Data, _ mailbox: Data, accountID: String) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/grants/accounts/\(accountID)", key: key)
    }

    func grantKey(key: Data, _ mailbox: Data, keyHash: Data, role: String) async throws {
        _ = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/grants/keys/\(b(keyHash))", key: key,
                           json: ["role": role])
    }

    func revokeKey(key: Data, _ mailbox: Data, keyHash: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/grants/keys/\(b(keyHash))", key: key)
    }

    func members(key: Data, _ mailbox: Data) async throws -> Members {
        try decode(Members.self, try await call("GET", "/v2/mailboxes/\(b(mailbox))/members", key: key).data)
    }

    /// Registers a reader id; returns the last sequence number it's treated
    /// as having. With no `forAccount` or `forKeyHash`, it's this device's.
    func addReader(key: Data, _ mailbox: Data, reader: Data, forAccount: String? = nil, forDevice: String? = nil,
                   forKeyHash: Data? = nil) async throws -> Int64 {
        var body: [String: String]?
        if let forAccount {
            body = ["accountId": forAccount]
            if let forDevice { body?["deviceId"] = forDevice }
        } else if let forKeyHash {
            body = ["keyHash": b(forKeyHash)]
        }
        let response = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/readers/\(b(reader))", key: key, json: body)
        struct Acked: Decodable { var ackedSeq: Int64? }
        return (try? JSONDecoder().decode(Acked.self, from: response.data))?.ackedSeq ?? 0
    }

    func removeReader(key: Data, _ mailbox: Data, reader: Data) async throws {
        _ = try await call("DELETE", "/v2/mailboxes/\(b(mailbox))/readers/\(b(reader))", key: key)
    }

    /// Sends one encrypted message; returns its sequence number.
    @discardableResult
    func send(key: Data, _ mailbox: Data, body: Data) async throws -> Int64 {
        struct Seq: Decodable { var seq: Int64? }
        let response = try await call("POST", "/v2/mailboxes/\(b(mailbox))/messages", key: key, octets: body)
        return (try? JSONDecoder().decode(Seq.self, from: response.data))?.seq ?? 0
    }

    /// Messages after `after`, oldest first.
    func fetch(key: Data, _ mailbox: Data, after: Int64, limit: Int = 100) async throws -> Page {
        struct Item: Decodable { var seq: Int64; var body: String }
        struct List: Decodable { var messages: [Item]?; var more: Bool? }
        let list = try decode(List.self, try await call(
            "GET", "/v2/mailboxes/\(b(mailbox))/messages?after=\(after)&limit=\(limit)", key: key).data)
        let messages = try (list.messages ?? []).map { Message(seq: $0.seq, body: try unb($0.body)) }
        return Page(messages: messages, more: list.more ?? false)
    }

    func ack(key: Data, _ mailbox: Data, reader: Data, upTo: Int64) async throws {
        struct Ack: Encodable { var reader: String; var upTo: Int64 }
        _ = try await call("POST", "/v2/mailboxes/\(b(mailbox))/ack", key: key,
                           body: try JSONEncoder().encode(Ack(reader: b(reader), upTo: upTo)))
    }

    // MARK: Invites

    /// Opens an invite for 72 hours; returns when it expires (ISO 8601).
    func createInvite(key: Data, token: Data) async throws -> String {
        struct Expires: Decodable { var expiresAt: String? }
        let response = try await call("POST", "/v2/invites", key: key, json: ["token": b(token)])
        return (try? JSONDecoder().decode(Expires.self, from: response.data))?.expiresAt ?? ""
    }

    /// The joiner's encrypted join request. Repeating the same bytes is safe.
    func requestInvite(token: Data, request: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/request", octets: request)
    }

    func inviteStatus(key: Data, token: Data) async throws -> InviteStatus {
        struct Status: Decodable { var state: String; var joinRequest: String? }
        let status = try decode(Status.self, try await call("GET", "/v2/invites/\(b(token))", key: key).data)
        return InviteStatus(state: status.state, joinRequest: try status.joinRequest.map(unb))
    }

    /// Stores the sealed welcome. Repeating the same bytes is safe.
    func approveInvite(key: Data, token: Data, welcome: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/approve", key: key, octets: welcome)
    }

    func declineInvite(key: Data, token: Data) async throws {
        _ = try await call("POST", "/v2/invites/\(b(token))/decline", key: key)
    }

    func cancelInvite(key: Data, token: Data) async throws {
        _ = try await call("DELETE", "/v2/invites/\(b(token))", key: key)
    }

    /// The joiner checks for the answer.
    func inviteResponse(token: Data) async throws -> InviteAnswer {
        // 202 with {"state"} while waiting; 200 with the sealed welcome.
        let response = try await call("GET", "/v2/invites/\(b(token))/response", accept: "*/*", expect: [200, 202])
        if response.status == 200 {
            return .approved(response.data)
        }
        struct State: Decodable { var state: String? }
        return .waiting((try? JSONDecoder().decode(State.self, from: response.data))?.state ?? "waiting")
    }

    /// The joiner has stored the welcome: the invite is used and deleted.
    func confirmResponse(token: Data) async throws {
        _ = try await call("DELETE", "/v2/invites/\(b(token))/response")
    }

    // MARK: Team cloud (SRS R11.7)

    private static let versionHeader = "Rockgel-Cloud-Version"
    private static let baseHeader = "Rockgel-Cloud-Base"
    private static let epochHeader = "Rockgel-Cloud-Epoch"
    private static let restoreHeader = "Rockgel-Restore-From"
    private static let cloudTimeout: TimeInterval = 15 * 60

    /// The team cloud, or nil if nobody has uploaded one yet.
    func getCloud(key: Data, _ mailbox: Data) async throws -> CloudCopy? {
        do {
            let response = try await call("GET", "/v2/mailboxes/\(b(mailbox))/cloud", key: key,
                                          accept: "application/octet-stream", timeout: Self.cloudTimeout)
            return try cloudCopy(response)
        } catch let error as ServerError where error.status == 404 && error.message == "no team cloud yet" {
            return nil
        }
    }

    /// Replaces the team cloud with `body` if the server's copy is still
    /// version `base` (0 if there is none yet). 409 means it changed.
    func putCloud(key: Data, _ mailbox: Data, body: Data, base: Int64, epoch: Int) async throws -> Int64 {
        let response = try await call("PUT", "/v2/mailboxes/\(b(mailbox))/cloud", key: key, octets: body,
                                      headers: [Self.baseHeader: String(base), Self.epochHeader: String(epoch)],
                                      timeout: Self.cloudTimeout)
        return try saved(response)
    }

    /// The team cloud's daily backups, newest first (SRS R11.7f).
    func cloudBackups(key: Data, _ mailbox: Data) async throws -> [CloudBackup] {
        struct List: Decodable { var backups: [CloudBackup]? }
        return try decode(List.self, try await call("GET", "/v2/mailboxes/\(b(mailbox))/cloud/backups", key: key).data)
            .backups ?? []
    }

    func downloadCloudBackup(key: Data, _ mailbox: Data, id: String) async throws -> CloudCopy {
        let path = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
        return try cloudCopy(try await call("GET", "/v2/mailboxes/\(b(mailbox))/cloud/backups/\(path)", key: key,
                                            accept: "application/octet-stream", timeout: Self.cloudTimeout))
    }

    /// A partner restores backup `from` with `body`, the plan encrypted for `epoch`.
    func restoreCloud(key: Data, _ mailbox: Data, body: Data, base: Int64, epoch: Int, from: String) async throws -> Int64 {
        try saved(try await call("POST", "/v2/mailboxes/\(b(mailbox))/cloud/restore", key: key, octets: body,
                                 headers: [Self.baseHeader: String(base), Self.epochHeader: String(epoch),
                                           Self.restoreHeader: from],
                                 timeout: Self.cloudTimeout))
    }

    /// Moves the old group mailbox's backups to `mailbox` after a new secret (SRS R11.7d).
    func moveCloud(key: Data, _ mailbox: Data, from: Data) async throws {
        _ = try await call("POST", "/v2/mailboxes/\(b(mailbox))/cloud/move", key: key, json: ["from": b(from)])
    }

    private func cloudCopy(_ response: Response) throws -> CloudCopy {
        guard let version = response.header(Self.versionHeader).flatMap(Int64.init),
              let epoch = response.header(Self.epochHeader).flatMap(Int.init), epoch >= 1
        else { throw ConnectionError() }
        return CloudCopy(body: response.data, version: version, epoch: epoch)
    }

    private func saved(_ response: Response) throws -> Int64 {
        struct Saved: Decodable { var version: Int64? }
        return try decode(Saved.self, response.data).version ?? 0
    }

    // MARK: HTTP

    private struct Response {
        let status: Int
        let data: Data
        let headers: [AnyHashable: Any]

        func header(_ name: String) -> String? {
            for (key, value) in headers where (key as? String)?.lowercased() == name.lowercased() {
                return value as? String
            }
            return nil
        }
    }

    private func b(_ data: Data) -> String { GroupCrypto.b64(data) }

    private func unb(_ text: String) throws -> Data {
        do { return try GroupCrypto.unb64(text) } catch { throw ConnectionError() }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw ConnectionError() }
    }

    private func call(_ method: String, _ path: String, key: Data? = nil, json: [String: String]?,
                      headers: [String: String] = [:]) async throws -> Response {
        try await call(method, path, key: key, body: try json.map { try JSONEncoder().encode($0) }, headers: headers)
    }

    private func call(_ method: String, _ path: String, key: Data? = nil, octets: Data,
                      headers: [String: String] = [:], timeout: TimeInterval = 60) async throws -> Response {
        try await call(method, path, key: key, body: octets, contentType: "application/octet-stream",
                       headers: headers, timeout: timeout)
    }

    /// One request. The server allows each key 60 requests a minute; a
    /// refused request did nothing, so it's sent again once the next minute
    /// starts, up to twice (as Android does).
    private func call(
        _ method: String, _ path: String, key: Data? = nil, body: Data? = nil,
        contentType: String = "application/json", accept: String = "application/json",
        headers: [String: String] = [:], timeout: TimeInterval = 60, expect: Set<Int>? = nil
    ) async throws -> Response {
        var attempt = 0
        while true {
            do {
                return try await callOnce(method, path, key: key, body: body, contentType: contentType,
                                          accept: accept, headers: headers, timeout: timeout, expect: expect)
            } catch let error as ServerError where error.status == 429 && key != nil && attempt < 2 {
                attempt += 1
                let now = Date().timeIntervalSince1970
                let wait = 60 - now.truncatingRemainder(dividingBy: 60) + 2
                try await Task.sleep(for: .seconds(wait))
            }
        }
    }

    private func callOnce(
        _ method: String, _ path: String, key: Data?, body: Data?, contentType: String, accept: String,
        headers: [String: String], timeout: TimeInterval, expect: Set<Int>?
    ) async throws -> Response {
        guard let url = URL(string: server + path) else { throw ConnectionError() }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue(accept, forHTTPHeaderField: "Accept")
        if let key { request.setValue("Bearer \(b(key))", forHTTPHeaderField: "Authorization") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw ConnectionError()
        }
        guard let http = response as? HTTPURLResponse else { throw ConnectionError() }
        let ok = expect.map { $0.contains(http.statusCode) } ?? (200..<300).contains(http.statusCode)
        guard ok else {
            struct ErrorBody: Decodable { var error: String? }
            throw ServerError(status: http.statusCode,
                              message: (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error)
        }
        return Response(status: http.statusCode, data: data, headers: http.allHeaderFields)
    }
}
