//
//  WifiSync.swift
//  Project iRockgel
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

// Wi-Fi sync between members of a team (docs/sync-protocol.md, "Wi-Fi
// sync", SRS R13): the tags, the encrypted connection, the membership check
// and the exchange of logged envelopes. Finding the other phones (DNS-SD)
// is `LanTransport`'s part. The Android app's version is `WifiSync.kt`.

/// The tags phones announce and look for ("Wi-Fi keys and tags").
nonisolated enum WifiTags {
    static let hourMillis: Int64 = 3_600_000
    private static let label = Data("rockgel/wifi/tag".utf8)

    /// Whole hours since 1970-01-01 UTC.
    static func hour(_ now: Int64) -> Int64 {
        now >= 0 ? now / hourMillis : (now - hourMillis + 1) / hourMillis
    }

    /// `hex(first 8 bytes of HMAC-SHA256(k, "rockgel/wifi/tag" || h))`, 16 hex characters.
    static func tag(key: Data, hour: Int64) -> String {
        var big = hour.bigEndian
        let hourBytes = withUnsafeBytes(of: &big) { Data($0) }
        return GroupCrypto.hmac(key: key, data: label + hourBytes).prefix(8)
            .map { String(format: "%02x", $0) }.joined()
    }

    /// The tags for `key` in the previous, current and next hour, allowing for clock differences.
    static func around(key: Data, now: Int64) -> [String] {
        (-1...1).map { tag(key: key, hour: hour(now) + Int64($0)) }
    }
}

/// Proves membership ("Proving membership"). The client speaks first.
nonisolated struct WifiHello: Codable, Equatable, Sendable {
    var protocolVersion: Int
    var memberId: String
    var device: String
    var epoch: Int
    var name: String
    var role: TeamRole
    /// The largest stamp applied from the group.
    var lastSeen: Stamp?
    /// base64url(ECDSA(device signing key, "rockgel/wifi/hello/v1" || transcript)).
    var sig: String

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol", memberId, device, epoch, name, role, lastSeen, sig
    }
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

    private struct Typed: Decodable { var type: String }
    private struct Ids: Codable { var type = "have"; var ids: [String] }
    private struct Bodies: Codable { var type = "envelopes"; var bodies: [String] }
    private struct Sealed: Codable { var type = "rekey"; var sealed: String }
    private struct Bare: Codable { var type: String }
    private struct TypedHello: Encodable {
        var type = "hello"
        var hello: WifiHello
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: Key.self)
            try container.encode(type, forKey: Key("type"))
            try hello.encode(to: encoder)
        }
    }
    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(_ string: String) { stringValue = string }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        switch self {
        case .hello(let hello): return try encoder.encode(TypedHello(hello: hello))
        case .have(let ids): return try encoder.encode(Ids(ids: ids))
        case .envelopes(let bodies): return try encoder.encode(Bodies(bodies: bodies))
        case .done: return try encoder.encode(Bare(type: "done"))
        case .rekey(let sealed): return try encoder.encode(Sealed(sealed: sealed))
        }
    }

    /// - Throws: `WifiProtocolError` for anything but a frame this app knows.
    static func decode(_ data: Data) throws -> WifiFrame {
        let decoder = JSONDecoder()
        do {
            switch try decoder.decode(Typed.self, from: data).type {
            case "hello": return .hello(try decoder.decode(WifiHello.self, from: data))
            case "have": return .have(try decoder.decode(Ids.self, from: data).ids)
            case "envelopes": return .envelopes(try decoder.decode(Bodies.self, from: data).bodies)
            case "done": return .done
            case "rekey": return .rekey(try decoder.decode(Sealed.self, from: data).sealed)
            default: throw WifiProtocolError("Not a frame this app knows")
            }
        } catch let error as WifiProtocolError {
            throw error
        } catch {
            throw WifiProtocolError("Not a frame this app knows")
        }
    }
}

/// The other phone broke the protocol, or isn't who it says: the connection is closed.
nonisolated struct WifiProtocolError: Error, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// A byte stream to another phone: a TCP connection, or a pipe in tests.
nonisolated protocol WifiStream: AnyObject, Sendable {
    func write(_ data: Data) async throws
    /// Exactly `count` bytes, or an error once `timeout` passes or the stream ends.
    func read(exactly count: Int, timeout: Duration) async throws -> Data
    func close()
}

/// The other phone answered nothing before the stream ended or timed out:
/// it may be busy with another phone, so it is tried again (not a refusal).
nonisolated struct WifiNoAnswer: Error {}

/// An encrypted Wi-Fi connection ("Connection"): fresh keys every time, from
/// an ephemeral ECDH and the key `k` for the matched tag. Frames are
/// `length (4 bytes) || AES-256-GCM(key, nonce, plaintext, aad = "RGW1")`,
/// with nonce = 4 zero bytes and a 64-bit counter per direction.
nonisolated final class WifiChannel {
    static let magic = Data("RGW1".utf8)
    /// Frames are at most 32 MiB.
    static let maxFrameBytes = 32 * 1024 * 1024
    /// The first frame, the hello, is at most 4 KiB.
    static let firstFrameBytes = 4 * 1024
    /// How long a read waits before the other phone has proved itself, and after.
    static let handshakeTimeout = Duration.seconds(5)
    static let provenTimeout = Duration.seconds(30)
    private static let randomBytes = 16
    private static let maxKeyBytes = 256
    private static let tagBytes = 16

    private let stream: WifiStream
    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    /// SHA-256(t || clientNonce || serverNonce || clientKey || serverKey), which each hello signs.
    let transcript: Data
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var timeout = WifiChannel.handshakeTimeout

    private init(stream: WifiStream, sendKey: Data, receiveKey: Data, transcript: Data) {
        self.stream = stream
        self.sendKey = SymmetricKey(data: sendKey)
        self.receiveKey = SymmetricKey(data: receiveKey)
        self.transcript = transcript
    }

    /// The connecting phone's side: sends its nonce and key first.
    ///
    /// - Parameter serverTag: the tag the other phone announced, `t` in the transcript.
    static func client(_ stream: WifiStream, k: Data, serverTag: String) async throws -> WifiChannel {
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let nonce = GroupCrypto.randomBytes(randomBytes)
        let myKey = ephemeral.publicKey.derRepresentation
        do {
            try await writeOpening(stream, nonce: nonce, key: myKey)
        } catch {
            throw WifiNoAnswer()
        }
        let (serverNonce, serverKey) = try await readOpening(stream)
        let transcript = GroupCrypto.sha256(Data(serverTag.utf8), nonce, serverNonce, myKey, serverKey)
        let keys = try keys(k: k, shared: shared(ephemeral, serverKey), transcript: transcript)
        return WifiChannel(stream: stream, sendKey: keys.c2s, receiveKey: keys.s2c, transcript: transcript)
    }

    /// The listening phone's side, for a connection to its announced tag `myTag`, made with key `k`.
    static func server(_ stream: WifiStream, k: Data, myTag: String) async throws -> WifiChannel {
        let (clientNonce, clientKey) = try await readOpening(stream)
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let nonce = GroupCrypto.randomBytes(randomBytes)
        let myKey = ephemeral.publicKey.derRepresentation
        try await writeOpening(stream, nonce: nonce, key: myKey)
        let transcript = GroupCrypto.sha256(Data(myTag.utf8), clientNonce, nonce, clientKey, myKey)
        let keys = try keys(k: k, shared: shared(ephemeral, clientKey), transcript: transcript)
        return WifiChannel(stream: stream, sendKey: keys.s2c, receiveKey: keys.c2s, transcript: transcript)
    }

    /// `c2s, s2c = HKDF-SHA256(ikm = k || shared, salt = transcript, info = "rockgel/wifi/c2s" | "rockgel/wifi/s2c")`.
    static func keys(k: Data, shared: Data, transcript: Data) -> (c2s: Data, s2c: Data) {
        let ikm = k + shared
        return (GroupCrypto.hkdf(ikm: ikm, salt: transcript, info: Data("rockgel/wifi/c2s".utf8)),
                GroupCrypto.hkdf(ikm: ikm, salt: transcript, info: Data("rockgel/wifi/s2c".utf8)))
    }

    private static func shared(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data) throws -> Data {
        do {
            return try GroupCrypto.ecdh(privateKey: mine.derRepresentation, theirPublicKey: theirs)
        } catch {
            throw WifiProtocolError("Bad key")
        }
    }

    private static func writeOpening(_ stream: WifiStream, nonce: Data, key: Data) async throws {
        try await stream.write(magic + nonce + Data([UInt8(key.count >> 8), UInt8(key.count & 0xff)]) + key)
    }

    private static func readOpening(_ stream: WifiStream) async throws -> (nonce: Data, key: Data) {
        let first: Data
        do {
            first = try await stream.read(exactly: magic.count, timeout: handshakeTimeout)
        } catch {
            // Closed or silent before answering at all: busy, not refused.
            throw WifiNoAnswer()
        }
        guard first == magic else { throw WifiProtocolError("Not a Rockgel Wi-Fi sync") }
        let nonce = try await stream.read(exactly: randomBytes, timeout: handshakeTimeout)
        let lengthBytes = try await stream.read(exactly: 2, timeout: handshakeTimeout)
        let length = Int(lengthBytes[lengthBytes.startIndex]) << 8 | Int(lengthBytes[lengthBytes.startIndex + 1])
        guard length > 0, length <= maxKeyBytes else { throw WifiProtocolError("Bad key length") }
        return (nonce, try await stream.read(exactly: length, timeout: handshakeTimeout))
    }

    func send(_ frame: WifiFrame) async throws {
        let sealed = try crypt(seal: true, key: sendKey, counter: sent, try frame.encoded())
        sent += 1
        guard sealed.count <= Self.maxFrameBytes else { throw WifiProtocolError("Frame too large") }
        let length = UInt32(sealed.count).bigEndian
        try await stream.write(withUnsafeBytes(of: length) { Data($0) } + sealed)
    }

    /// Reads one frame of at most `maxBytes`, checked before anything is set aside.
    ///
    /// - Throws: `WifiProtocolError` if it doesn't decrypt or isn't a frame this app knows.
    func receive(maxBytes: Int = WifiChannel.maxFrameBytes) async throws -> WifiFrame {
        let lengthBytes = try await stream.read(exactly: 4, timeout: timeout)
        let length = lengthBytes.reduce(0) { $0 << 8 | Int($1) }
        guard length >= Self.tagBytes, length <= maxBytes else { throw WifiProtocolError("Bad frame length") }
        let sealed = try await stream.read(exactly: length, timeout: timeout)
        let plaintext: Data
        do {
            plaintext = try crypt(seal: false, key: receiveKey, counter: received, sealed)
        } catch {
            throw WifiProtocolError("A frame doesn't decrypt")
        }
        received += 1
        return try WifiFrame.decode(plaintext)
    }

    /// The other phone proved it is a member: reads may wait longer.
    func proven() {
        timeout = Self.provenTimeout
    }

    func close() {
        stream.close()
    }

    private func crypt(seal: Bool, key: SymmetricKey, counter: UInt64, _ data: Data) throws -> Data {
        var big = counter.bigEndian
        let nonce = try AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: &big) { Data($0) })
        if seal {
            let box = try AES.GCM.seal(data, using: key, nonce: nonce, authenticating: Self.magic)
            return box.ciphertext + box.tag
        }
        guard data.count >= Self.tagBytes else { throw WifiProtocolError("Short frame") }
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: data.dropLast(Self.tagBytes),
                                        tag: data.suffix(Self.tagBytes))
        return try AES.GCM.open(box, using: key, authenticating: Self.magic)
    }
}

/// One Wi-Fi sync with one other phone of the team ("Proving membership",
/// "Syncing with a member", "Passing on a new group secret"). The network
/// part reads the group's state but changes nothing; `GroupClient.finishWifi`
/// then applies the `Outcome` under the client's lock.
final class WifiExchange {
    /// The Wi-Fi sync protocol this app speaks.
    static let protocolVersion = 2
    // Base64 makes a frame a third larger, and JSON adds a little.
    private static let maxBatchChars = 24 * 1024 * 1024
    /// A group mailbox message is at most 4 MiB.
    private static let maxEnvelopeBytes = 4 * 1024 * 1024
    private static let maxEnvelopes = 100_000

    /// How one connection ended.
    enum Outcome {
        /// Synced with `member`: the envelopes it sent, still to apply.
        case synced(member: Member, device: String, name: String, received: [Data])
        /// The other phone was behind: it got its sealed rekey.
        case passedRekey(Member)
        /// This phone was behind: `sealed` is its rekey, still to open.
        case gotRekey(member: Member, sealed: String)
        /// A member on a newer app: "Update Rockgel on both phones".
        case updateNeeded(Member)
        /// Not a member of this team now, or a check failed: not tried again in this sync (SRS R13.6b).
        case refused
        /// Behind or ahead with nothing to pass on.
        case nothingToDo
    }

    private let client: GroupClient

    init(client: GroupClient) {
        self.client = client
    }

    /// As the phone that connected, to a service that announced `serverTag`, with the key for that tag.
    func asClient(_ stream: WifiStream, k: Data, serverTag: String) async throws -> Outcome {
        let channel = try await WifiChannel.client(stream, k: k, serverTag: serverTag)
        try await channel.send(.hello(try client.wifiHello(transcript: channel.transcript)))
        guard case .hello(let theirs) = try await channel.receive(maxBytes: WifiChannel.firstFrameBytes),
              let member = client.checkWifiHello(theirs, transcript: channel.transcript)
        else { return .refused }
        channel.proven()
        return try await afterHellos(channel, member: member, theirs: theirs, isClient: true)
    }

    /// As the phone that was connected to, on its announced tag `myTag` with key `k`.
    func asServer(_ stream: WifiStream, k: Data, myTag: String) async throws -> Outcome {
        let channel = try await WifiChannel.server(stream, k: k, myTag: myTag)
        guard case .hello(let theirs) = try await channel.receive(maxBytes: WifiChannel.firstFrameBytes),
              let member = client.checkWifiHello(theirs, transcript: channel.transcript)
        else { return .refused }
        try await channel.send(.hello(try client.wifiHello(transcript: channel.transcript)))
        channel.proven()
        return try await afterHellos(channel, member: member, theirs: theirs, isClient: false)
    }

    private func afterHellos(_ channel: WifiChannel, member: Member, theirs: WifiHello,
                             isClient: Bool) async throws -> Outcome {
        guard theirs.protocolVersion == Self.protocolVersion else { return .updateNeeded(member) }
        let epoch = client.state.epoch
        if theirs.epoch < epoch {
            // The phone on the newer epoch passes on the other's rekey, then the connection ends.
            guard let sealed = client.sealedRekey(for: member.id) else { return .nothingToDo }
            try await channel.send(.rekey(sealed))
            return .passedRekey(member)
        }
        if theirs.epoch > epoch {
            guard case .rekey(let sealed) = try await channel.receive() else {
                throw WifiProtocolError("Expected a rekey")
            }
            return .gotRekey(member: member, sealed: sealed)
        }
        let received = try await exchange(channel, theirs: theirs, isClient: isClient)
        return .synced(member: member, device: theirs.device, name: theirs.name, received: received)
    }

    // have → have → the server's envelopes → the client's envelopes → done → done.
    private func exchange(_ channel: WifiChannel, theirs: WifiHello, isClient: Bool) async throws -> [Data] {
        let log = client.log
        // Only envelopes this phone can still send: the other phone waits for each one it lacks.
        let mine = log.entries(epoch: theirs.epoch).filter { log.hasBody($0.id) }
        let myShort = mine.map { EnvelopeLog.shortID($0.id) }
        let theirShort: Set<String>
        if isClient {
            try await channel.send(.have(myShort))
            guard case .have(let ids) = try await channel.receive() else { throw WifiProtocolError("Expected have") }
            theirShort = Set(ids)
        } else {
            guard case .have(let ids) = try await channel.receive() else { throw WifiProtocolError("Expected have") }
            theirShort = Set(ids)
            try await channel.send(.have(myShort))
        }
        let toSend = mine.filter { !theirShort.contains(EnvelopeLog.shortID($0.id)) }.compactMap { log.body($0.id) }
        // A phone away for more than 30 days gets the whole plan first (SRS R13.4).
        let snapshot = client.needsWifiSnapshot(theirs.lastSeen) ? [client.wifiSnapshot()].compactMap { $0 } : []
        let expected = theirShort.subtracting(myShort)

        let received: [Data]
        if isClient {
            received = try await receiveEnvelopes(channel, expected: expected)
            try await sendEnvelopes(channel, snapshot + toSend)
            try await channel.send(.done)
            guard try await channel.receive() == .done else { throw WifiProtocolError("Expected done") }
        } else {
            try await sendEnvelopes(channel, snapshot + toSend)
            received = try await receiveEnvelopes(channel, expected: expected)
            guard try await channel.receive() == .done else { throw WifiProtocolError("Expected done") }
            try await channel.send(.done)
        }
        return received
    }

    // In frames of at most 32 MiB; always at least one, so the other phone knows there is nothing.
    private func sendEnvelopes(_ channel: WifiChannel, _ bodies: [Data]) async throws {
        var batch: [String] = []
        var size = 0
        for body in bodies {
            let encoded = GroupCrypto.b64(body)
            if !batch.isEmpty && size + encoded.count > Self.maxBatchChars {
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
                throw WifiProtocolError("Expected envelopes")
            }
            for encoded in bodies {
                guard let body = try? GroupCrypto.unb64(encoded) else { throw WifiProtocolError("Bad envelope") }
                // Arrived, even if too large to keep: waiting for it again would never end.
                missing.remove(EnvelopeLog.shortID(EnvelopeLog.id(of: body)))
                if body.count > Self.maxEnvelopeBytes { continue }
                received.append(body)
            }
            if received.count > Self.maxEnvelopes { throw WifiProtocolError("Too many envelopes") }
        } while !missing.isEmpty
        return received
    }
}
