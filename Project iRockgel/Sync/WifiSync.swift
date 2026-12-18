//
//  WifiSync.swift
//  Project iRockgel
//

import Foundation

// Wi-Fi sync between members of a team (docs/sync-protocol.md, "Wi-Fi
// sync", SRS R13): the tags, the encrypted connection, the membership check
// and the exchange of logged envelopes. Finding the other phones (Bonjour)
// is WifiTransport's part.

/// The tags phones announce and look for ("Wi-Fi keys and tags").
nonisolated enum WifiTags {
    private static let label = Data("rockgel/wifi/tag".utf8)
    static let hourMillis: Int64 = 3_600_000

    /// Whole hours since 1970-01-01 UTC.
    static func hour(_ now: Int64) -> Int64 {
        now >= 0 ? now / hourMillis : (now - hourMillis + 1) / hourMillis
    }

    /// `hex(first 8 bytes of HMAC-SHA256(k, "rockgel/wifi/tag" || h))`, 16 hex characters.
    static func tag(_ key: Data, hour: Int64) -> String {
        GroupCrypto.hmac(key: key, data: label + GroupCrypto.long8(UInt64(bitPattern: hour)))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    /// The tags for `key` in the previous, current and next hour, allowing for clock differences.
    static func around(_ key: Data, now: Int64) -> [String] {
        (-1...1).map { tag(key, hour: hour(now) + Int64($0)) }
    }
}

/// Proves membership ("Proving membership"). The client speaks first.
nonisolated struct WifiHello: Equatable, Sendable {
    var protocolVersion: Int
    var memberId: String
    var device: String
    var epoch: Int
    var name: String
    var role: Role
    var lastSeen: Stamp?
    var sig: String
}

/// What a Wi-Fi connection carries after the handshake: UTF-8 JSON objects with a `type`.
nonisolated enum WifiFrame: Equatable, Sendable {
    case hello(WifiHello)
    /// The first 16 bytes of each envelope id in the sender's log, base64url.
    case have([String])
    /// Envelopes, byte for byte as on the group mailbox, base64url.
    case envelopes([String])
    case done
    /// A member's sealed `rekey` from the rekey bundle, for a phone that missed it (SRS R13.5c).
    case rekey(String)
}

nonisolated extension WifiFrame: Codable {
    private enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol"
        case memberId, device, epoch, name, role, lastSeen, sig, ids, bodies, sealed
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "hello":
            self = .hello(WifiHello(
                protocolVersion: try c.decode(Int.self, forKey: .protocolVersion),
                memberId: try c.decode(String.self, forKey: .memberId),
                device: try c.decode(String.self, forKey: .device),
                epoch: try c.decode(Int.self, forKey: .epoch),
                name: try c.decodeIfPresent(String.self, forKey: .name) ?? "",
                role: try c.decode(Role.self, forKey: .role),
                lastSeen: try c.decodeIfPresent(Stamp.self, forKey: .lastSeen),
                sig: try c.decode(String.self, forKey: .sig)
            ))
        case "have": self = .have(try c.decode([String].self, forKey: .ids))
        case "envelopes": self = .envelopes(try c.decode([String].self, forKey: .bodies))
        case "done": self = .done
        case "rekey": self = .rekey(try c.decode(String.self, forKey: .sealed))
        default: throw GroupProtocolError.invalid("Unknown frame")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .hello(let hello):
            try c.encode("hello", forKey: .type)
            try c.encode(hello.protocolVersion, forKey: .protocolVersion)
            try c.encode(hello.memberId, forKey: .memberId)
            try c.encode(hello.device, forKey: .device)
            try c.encode(hello.epoch, forKey: .epoch)
            try c.encode(hello.name, forKey: .name)
            try c.encode(hello.role, forKey: .role)
            try c.encodeIfPresent(hello.lastSeen, forKey: .lastSeen)
            try c.encode(hello.sig, forKey: .sig)
        case .have(let ids):
            try c.encode("have", forKey: .type)
            try c.encode(ids, forKey: .ids)
        case .envelopes(let bodies):
            try c.encode("envelopes", forKey: .type)
            try c.encode(bodies, forKey: .bodies)
        case .done:
            try c.encode("done", forKey: .type)
        case .rekey(let sealed):
            try c.encode("rekey", forKey: .type)
            try c.encode(sealed, forKey: .sealed)
        }
    }
}

/// The other phone broke the protocol, or isn't who it says: the connection is closed.
nonisolated struct WifiProtocolError: Error {
    let message: String
}

/// A byte stream to another phone: a TCP connection on iOS, anything in tests.
nonisolated protocol WifiConnection: AnyObject, Sendable {
    func send(_ data: Data) async throws
    /// Reads exactly `count` bytes, or throws after `timeout` seconds.
    func receive(_ count: Int, timeout: TimeInterval) async throws -> Data
    func close()
}

/// An encrypted Wi-Fi connection ("Connection"): fresh keys every time, from
/// an ephemeral ECDH and the key `k` for the matched tag.
///
/// Frames are `length (4 bytes) || AES-256-GCM(key, nonce, plaintext, aad = "RGW1")`,
/// with nonce = 4 zero bytes and a 64-bit counter per direction.
nonisolated final class WifiChannel: @unchecked Sendable {
    private static let magic = Data("RGW1".utf8)
    private static let randomBytes = 16
    private static let maxKeyBytes = 256
    /// Frames are at most 32 MiB.
    static let maxFrameBytes = 32 * 1024 * 1024
    /// The first frame, the hello, is at most 4 KiB.
    static let firstFrameBytes = 4 * 1024
    /// How long a read waits before the other phone has proved itself.
    static let handshakeTimeout: TimeInterval = 5
    /// And once it has.
    static let provenTimeout: TimeInterval = 30

    private let connection: WifiConnection
    private let sendKey: Data
    private let receiveKey: Data
    /// SHA-256(t || clientNonce || serverNonce || clientKey || serverKey), which each hello signs.
    let transcript: Data
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var timeout = WifiChannel.handshakeTimeout

    private init(connection: WifiConnection, sendKey: Data, receiveKey: Data, transcript: Data) {
        self.connection = connection
        self.sendKey = sendKey
        self.receiveKey = receiveKey
        self.transcript = transcript
    }

    func send(_ frame: WifiFrame) async throws {
        let plaintext = try JSONEncoder().encode(frame)
        let sealed = try GroupCrypto.gcmSeal(key: sendKey, nonce: Self.nonce(sent), plaintext: plaintext, aad: Self.magic)
        sent += 1
        guard sealed.count <= Self.maxFrameBytes else { throw WifiProtocolError(message: "Frame too large") }
        try await connection.send(Self.int4(sealed.count) + sealed)
    }

    /// Reads one frame of at most `maxBytes`, checked before anything is set aside.
    ///
    /// - Throws: `WifiProtocolError` if it doesn't decrypt or isn't a frame this app knows.
    func receive(maxBytes: Int = WifiChannel.maxFrameBytes) async throws -> WifiFrame {
        let length = Self.readInt4(try await connection.receive(4, timeout: timeout))
        guard length >= GroupCrypto.tagLength, length <= maxBytes else { throw WifiProtocolError(message: "Bad frame length") }
        let sealed = try await connection.receive(length, timeout: timeout)
        let plaintext: Data
        do {
            plaintext = try GroupCrypto.gcmOpen(key: receiveKey, nonce: Self.nonce(received), sealed: sealed, aad: Self.magic)
        } catch {
            throw WifiProtocolError(message: "A frame doesn't decrypt")
        }
        received += 1
        do {
            return try JSONDecoder().decode(WifiFrame.self, from: plaintext)
        } catch {
            throw WifiProtocolError(message: "Not a frame this app knows")
        }
    }

    /// The other phone proved it is a member: reads may wait longer.
    func proven() {
        timeout = Self.provenTimeout
    }

    /// The connecting phone's side: sends its nonce and key first.
    ///
    /// - Parameter serverTag: the tag the other phone announced, `t` in the transcript.
    static func client(_ connection: WifiConnection, k: Data, serverTag: String) async throws -> WifiChannel {
        let ephemeral = GroupCrypto.newKeyPair()
        let nonce = GroupCrypto.randomBytes(randomBytes)
        try await connection.send(opening(nonce, ephemeral.publicDER))
        let (serverNonce, serverKey) = try await readOpening(connection)
        let transcript = GroupCrypto.sha256(Data(serverTag.utf8), nonce, serverNonce, ephemeral.publicDER, serverKey)
        let (c2s, s2c) = try keys(k, ephemeral.privateDER, serverKey, transcript)
        return WifiChannel(connection: connection, sendKey: c2s, receiveKey: s2c, transcript: transcript)
    }

    /// The listening phone's side, for a connection to its announced tag `myTag` made with key `k`.
    static func server(_ connection: WifiConnection, k: Data, myTag: String) async throws -> WifiChannel {
        let (clientNonce, clientKey) = try await readOpening(connection)
        let ephemeral = GroupCrypto.newKeyPair()
        let nonce = GroupCrypto.randomBytes(randomBytes)
        try await connection.send(opening(nonce, ephemeral.publicDER))
        let transcript = GroupCrypto.sha256(Data(myTag.utf8), clientNonce, nonce, clientKey, ephemeral.publicDER)
        let (c2s, s2c) = try keys(k, ephemeral.privateDER, clientKey, transcript)
        return WifiChannel(connection: connection, sendKey: s2c, receiveKey: c2s, transcript: transcript)
    }

    private static func opening(_ nonce: Data, _ key: Data) -> Data {
        magic + nonce + Data([UInt8(key.count >> 8), UInt8(key.count & 0xFF)]) + key
    }

    private static func readOpening(_ connection: WifiConnection) async throws -> (nonce: Data, key: Data) {
        let head = try await connection.receive(magic.count + randomBytes + 2, timeout: handshakeTimeout)
        guard head.prefix(magic.count) == magic else { throw WifiProtocolError(message: "Not a Rockgel Wi-Fi sync") }
        let bytes = [UInt8](head)
        let nonce = Data(bytes[magic.count..<(magic.count + randomBytes)])
        let length = Int(bytes[magic.count + randomBytes]) << 8 | Int(bytes[magic.count + randomBytes + 1])
        guard length > 0, length <= maxKeyBytes else { throw WifiProtocolError(message: "Bad key length") }
        return (nonce, try await connection.receive(length, timeout: handshakeTimeout))
    }

    private static func keys(_ k: Data, _ myPrivate: Data, _ theirKey: Data, _ transcript: Data) throws -> (Data, Data) {
        let shared: Data
        do {
            shared = try GroupCrypto.ecdh(privateDER: myPrivate, publicDER: theirKey)
        } catch {
            throw WifiProtocolError(message: "Bad key")
        }
        let ikm = k + shared
        return (
            GroupCrypto.hkdf(ikm: ikm, salt: transcript, info: Data("rockgel/wifi/c2s".utf8)),
            GroupCrypto.hkdf(ikm: ikm, salt: transcript, info: Data("rockgel/wifi/s2c".utf8))
        )
    }

    private static func nonce(_ counter: UInt64) -> Data {
        Data(count: 4) + GroupCrypto.long8(counter)
    }

    private static func int4(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) }
    }

    private static func readInt4(_ data: Data) -> Int {
        Int(data.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
    }
}

/// One Wi-Fi sync with one other phone of the team ("Proving membership",
/// "Syncing with a member", "Passing on a new group secret"). The network
/// part reads the group's state but changes nothing;
/// `GroupClient.finishWifi` then applies the `Outcome` under the client's lock.
@MainActor
final class WifiExchange {
    /// The Wi-Fi sync protocol this app speaks.
    nonisolated static let protocolVersion = 2
    // Base64 makes a frame a third larger, and JSON adds a little.
    private nonisolated static let maxBatchCharacters = 24 * 1024 * 1024
    /// A group mailbox message is at most 4 MiB.
    private nonisolated static let maxEnvelopeBytes = 4 * 1024 * 1024
    private nonisolated static let maxEnvelopes = 100_000

    /// How one connection ended.
    enum Outcome {
        /// Synced with `member`: the envelopes it sent, still to apply.
        case synced(member: Member, device: String, name: String, received: [Data])
        /// The other phone was behind: it got its sealed rekey.
        case passedRekey(Member)
        /// This phone was behind: `sealed` is its rekey, still to open.
        case gotRekey(Member, sealed: String)
        /// A member on a newer app: "Update Rockgel on both phones".
        case updateNeeded(Member)
        /// Not a member of this team now, or the check failed: not tried again in this sync (SRS R13.6b).
        case refused
        /// Behind or ahead with nothing to pass on.
        case nothingToDo
    }

    private let client: GroupClient

    init(_ client: GroupClient) {
        self.client = client
    }

    /// As the phone that connected, to a service that announced `serverTag`, with the key for that tag.
    func asClient(_ connection: WifiConnection, k: Data, serverTag: String) async throws -> Outcome {
        let channel = try await WifiChannel.client(connection, k: k, serverTag: serverTag)
        try await channel.send(.hello(try client.wifiHello(transcript: channel.transcript)))
        guard case .hello(let theirs) = try await channel.receive(maxBytes: WifiChannel.firstFrameBytes),
              let member = client.checkWifiHello(theirs, transcript: channel.transcript)
        else { return .refused }
        channel.proven()
        return try await afterHellos(channel, member: member, theirs: theirs, isClient: true)
    }

    /// As the phone that was connected to, on its announced tag `myTag` with key `k`.
    func asServer(_ connection: WifiConnection, k: Data, myTag: String) async throws -> Outcome {
        let channel = try await WifiChannel.server(connection, k: k, myTag: myTag)
        guard case .hello(let theirs) = try await channel.receive(maxBytes: WifiChannel.firstFrameBytes),
              let member = client.checkWifiHello(theirs, transcript: channel.transcript)
        else { return .refused }
        try await channel.send(.hello(try client.wifiHello(transcript: channel.transcript)))
        channel.proven()
        return try await afterHellos(channel, member: member, theirs: theirs, isClient: false)
    }

    private func afterHellos(_ channel: WifiChannel, member: Member, theirs: WifiHello, isClient: Bool) async throws -> Outcome {
        if theirs.protocolVersion != Self.protocolVersion { return .updateNeeded(member) }
        let epoch = client.state.epoch
        if theirs.epoch < epoch {
            // The phone on the newer epoch passes on the other's rekey, then the connection ends.
            guard let sealed = client.sealedRekey(for: member.id) else { return .nothingToDo }
            try await channel.send(.rekey(sealed))
            return .passedRekey(member)
        }
        if theirs.epoch > epoch {
            guard case .rekey(let sealed) = try await channel.receive() else {
                throw WifiProtocolError(message: "Expected a rekey")
            }
            return .gotRekey(member, sealed: sealed)
        }
        let received = try await exchange(channel, theirs: theirs, isClient: isClient)
        return .synced(member: member, device: theirs.device, name: theirs.name, received: received)
    }

    // have → have → the server's envelopes → the client's envelopes → done → done.
    private func exchange(_ channel: WifiChannel, theirs: WifiHello, isClient: Bool) async throws -> [Data] {
        let log = client.log
        let mine = log.entries(epoch: theirs.epoch)
        let myShort = mine.map { EnvelopeLog.shortID($0.id) }
        let theirShort: Set<String>
        if isClient {
            try await channel.send(.have(myShort))
            theirShort = Set(try await receiveHave(channel))
        } else {
            theirShort = Set(try await receiveHave(channel))
            try await channel.send(.have(myShort))
        }
        let toSend = mine.filter { !theirShort.contains(EnvelopeLog.shortID($0.id)) }.compactMap { log.body($0.id) }
        // A phone away for more than 30 days gets the whole plan first (SRS R13.4).
        let snapshot = client.needsWifiSnapshot(lastSeen: theirs.lastSeen) ? client.wifiSnapshot().map { [$0] } ?? [] : []
        let expected = theirShort.subtracting(myShort)

        let received: [Data]
        if isClient {
            received = try await receiveEnvelopes(channel, expected: expected)
            try await sendEnvelopes(channel, snapshot + toSend)
            try await channel.send(.done)
            guard try await channel.receive() == .done else { throw WifiProtocolError(message: "Expected done") }
        } else {
            try await sendEnvelopes(channel, snapshot + toSend)
            received = try await receiveEnvelopes(channel, expected: expected)
            guard try await channel.receive() == .done else { throw WifiProtocolError(message: "Expected done") }
            try await channel.send(.done)
        }
        return received
    }

    private func receiveHave(_ channel: WifiChannel) async throws -> [String] {
        guard case .have(let ids) = try await channel.receive() else { throw WifiProtocolError(message: "Expected have") }
        return ids
    }

    // In frames of at most 32 MiB; always at least one, so the other phone knows there is nothing.
    private func sendEnvelopes(_ channel: WifiChannel, _ bodies: [Data]) async throws {
        var batch: [String] = []
        var size = 0
        for body in bodies {
            let encoded = GroupCrypto.b64(body)
            if !batch.isEmpty && size + encoded.count > Self.maxBatchCharacters {
                try await channel.send(.envelopes(batch))
                batch = []
                size = 0
            }
            batch.append(encoded)
            size += encoded.count + 3
        }
        try await channel.send(.envelopes(batch))
    }

    // Reads envelopes frames until every one the other phone has and this one lacks arrived.
    private func receiveEnvelopes(_ channel: WifiChannel, expected: Set<String>) async throws -> [Data] {
        var missing = expected
        var received: [Data] = []
        repeat {
            guard case .envelopes(let bodies) = try await channel.receive() else {
                throw WifiProtocolError(message: "Expected envelopes")
            }
            for encoded in bodies {
                guard let body = try? GroupCrypto.unb64(encoded) else { throw WifiProtocolError(message: "Bad envelope") }
                if body.count > Self.maxEnvelopeBytes { continue }
                received.append(body)
                missing.remove(EnvelopeLog.shortID(EnvelopeLog.idOf(body)))
            }
            if received.count > Self.maxEnvelopes { throw WifiProtocolError(message: "Too many envelopes") }
        } while !missing.isEmpty
        return received
    }
}
