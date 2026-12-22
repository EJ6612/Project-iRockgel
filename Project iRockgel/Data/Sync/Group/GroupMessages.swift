//
//  GroupMessages.swift
//  Project iRockgel
//

import Foundation

/// The JSON that a team's phones exchange (docs/sync-protocol.md, "Message
/// formats"). Binary values are unpadded base64url. Unknown fields are
/// ignored and a message of an unknown type is skipped, so a newer app can
/// add to them. Optional fields that are nil are left out, as Android does.

/// The team's sync method, fixed when it's made (SRS R11.1e).
nonisolated enum SyncMethod: String, Codable, Sendable {
    /// Online sync through the server, with Wi-Fi sync as a backup.
    case server
    /// Wi-Fi sync only; never uses a server.
    case wifi
}

/// The group record, carried by every welcome and snapshot.
nonisolated struct GroupRecord: Codable, Equatable, Sendable {
    var method: SyncMethod
    /// The group's server; nil for a Wi-Fi-only group.
    var server: String?
    /// Milliseconds since 1970.
    var createdAt: Int64
}

nonisolated extension TeamRole: Codable {}

/// One of a member's devices ("Device ids, keys and certificates").
nonisolated struct MemberDevice: Codable, Equatable, Sendable {
    var id: String
    var signingPub: String
    /// The certificate's exact JSON bytes, base64url (`DeviceCert`).
    var cert: String?
    /// ECDSA(identity key, "rockgel/device-cert/v1" || cert bytes), base64url.
    var certSig: String?

    /// True if `member`'s identity key vouches for this device: by a
    /// certificate, or with none, by being the member's own single device.
    func isValid(for member: Member) -> Bool {
        guard let cert, let certSig else { return id == member.id && signingPub == member.signingPub }
        guard let bytes = try? GroupCrypto.unb64(cert),
              let parsed = try? JSONDecoder().decode(DeviceCert.self, from: bytes),
              let identity = try? GroupCrypto.unb64(member.signingPub),
              let signature = try? GroupCrypto.unb64(certSig)
        else { return false }
        return parsed.member == member.id && parsed.device == id && parsed.signingPub == signingPub
            && GroupCrypto.verify(publicKey: identity, DeviceCert.label + bytes, signature: signature)
    }

    /// A device of `memberID`, with a certificate signed by the member's identity key.
    static func certified(memberID: String, deviceID: String, signingPub: String,
                          identityKey: Data, issued: Int64) throws -> MemberDevice {
        let cert = try GroupJSON.encode(DeviceCert(member: memberID, device: deviceID, signingPub: signingPub,
                                                   issued: issued))
        let signature = try GroupCrypto.sign(privateKey: identityKey, DeviceCert.label + cert)
        return MemberDevice(id: deviceID, signingPub: signingPub, cert: GroupCrypto.b64(cert),
                            certSig: GroupCrypto.b64(signature))
    }
}

/// Ties a device and its signing key to a member.
nonisolated struct DeviceCert: Codable, Equatable, Sendable {
    static let label = Data("rockgel/device-cert/v1".utf8)
    var member: String
    var device: String
    var signingPub: String
    /// Milliseconds since 1970.
    var issued: Int64
}

/// One entry of the roster, the team's member list ("The roster").
nonisolated struct Member: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var role: TeamRole
    var name: String
    /// Identity ECDSA P-256 public key, X.509 DER.
    var signingPub: String
    /// Identity ECDH P-256 public key, X.509 DER.
    var agreementPub: String
    var devices: [MemberDevice] = []
    var accountId: String?
    /// SHA-256 of a viewer's device key.
    var deviceKeyHash: String?
    var inboxId: String?
    var inboxSendKey: String?
    /// For a vendor account, the vendor it's linked to (SRS R11.3a).
    var vendorId: String?

    init(id: String, role: TeamRole, name: String, signingPub: String, agreementPub: String,
         devices: [MemberDevice] = [], accountId: String? = nil, deviceKeyHash: String? = nil,
         inboxId: String? = nil, inboxSendKey: String? = nil, vendorId: String? = nil) {
        self.id = id
        self.role = role
        self.name = name
        self.signingPub = signingPub
        self.agreementPub = agreementPub
        self.devices = devices
        self.accountId = accountId
        self.deviceKeyHash = deviceKeyHash
        self.inboxId = inboxId
        self.inboxSendKey = inboxSendKey
        self.vendorId = vendorId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(TeamRole.self, forKey: .role)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        signingPub = try c.decode(String.self, forKey: .signingPub)
        agreementPub = try c.decode(String.self, forKey: .agreementPub)
        devices = try c.decodeIfPresent([MemberDevice].self, forKey: .devices) ?? []
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        deviceKeyHash = try c.decodeIfPresent(String.self, forKey: .deviceKeyHash)
        inboxId = try c.decodeIfPresent(String.self, forKey: .inboxId)
        inboxSendKey = try c.decodeIfPresent(String.self, forKey: .inboxSendKey)
        vendorId = try c.decodeIfPresent(String.self, forKey: .vendorId)
    }

    func device(_ id: String) -> MemberDevice? { devices.first { $0.id == id } }

    /// The signing key of device `deviceID`, if it's this member's and vouched for.
    func deviceSigningKey(_ deviceID: String) -> Data? {
        guard let device = device(deviceID), device.isValid(for: self) else { return nil }
        return try? GroupCrypto.unb64(device.signingPub)
    }
}

/// A hybrid logical clock stamp, `[wallMillis, counter, deviceId]` on the
/// wire, compared in that order. The larger stamp wins (SRS R11.4e).
nonisolated struct Stamp: Codable, Equatable, Comparable, Hashable, Sendable {
    var wallMillis: Int64
    var counter: Int64
    var deviceId: String

    init(_ wallMillis: Int64, _ counter: Int64 = 0, _ deviceId: String) {
        self.wallMillis = wallMillis
        self.counter = counter
        self.deviceId = deviceId
    }

    static func < (a: Stamp, b: Stamp) -> Bool {
        (a.wallMillis, a.counter, a.deviceId) < (b.wallMillis, b.counter, b.deviceId)
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        guard c.count == 3 else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "A stamp has 3 parts")
        }
        wallMillis = try c.decode(Int64.self)
        counter = try c.decode(Int64.self)
        deviceId = try c.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(wallMillis)
        try c.encode(counter)
        try c.encode(deviceId)
    }
}

/// One item's latest state.
nonisolated struct ItemChange: Codable, Equatable, Sendable {
    static let upsert = "upsert"
    static let delete = "delete"

    /// "upsert" with the whole `row`, or "delete".
    var op: String
    /// The item's type, e.g. "events" (`SyncTable`).
    var table: String
    /// Its id, or its columns joined with "|" for a link or a checklist date.
    var key: String
    var stamp: Stamp
    /// Its fields in the backup format; nil for a delete.
    var row: [String: JSONValue]?

    var isDelete: Bool { op == Self.delete || row == nil }
}

/// The wedding date and when it last changed (SRS R11.4e).
nonisolated struct WeddingDateValue: Codable, Equatable, Sendable {
    /// e.g. "2027-04-17".
    var date: String?
    var stamp: Stamp
}

/// A batch of item changes, and the wedding date if it changed.
nonisolated struct ChangesPayload: Codable, Equatable, Sendable {
    var changes: [ItemChange] = []
    var weddingDate: WeddingDateValue?
}

/// A roster change ("The roster").
nonisolated struct RosterPayload: Codable, Equatable, Sendable {
    static let add = "add", update = "update", remove = "remove"
    static let deviceAdd = "device-add", deviceRemove = "device-remove"

    var action: String
    /// The member for add, update and remove; the member id for device changes.
    var member: JSONValue
    /// The new device for device-add; its id for device-remove.
    var device: JSONValue?

    var memberEntry: Member? { try? GroupJSON.convert(member) }
    var memberID: String? { member.stringValue }
    var addedDevice: MemberDevice? { device.flatMap { try? GroupJSON.convert($0) } }
    var removedDeviceID: String? { device?.stringValue }

    static func of(_ action: String, _ member: Member) throws -> RosterPayload {
        RosterPayload(action: action, member: try GroupJSON.value(member))
    }

    static func deviceAdd(memberID: String, device: MemberDevice) throws -> RosterPayload {
        RosterPayload(action: Self.deviceAdd, member: .string(memberID), device: try GroupJSON.value(device))
    }

    static func deviceRemove(memberID: String, deviceID: String) -> RosterPayload {
        RosterPayload(action: Self.deviceRemove, member: .string(memberID), device: .string(deviceID))
    }
}

/// The whole plan and roster: the team cloud's content (SRS R11.7).
nonisolated struct SnapshotPayload: Codable, Equatable, Sendable {
    var group: GroupRecord
    var epoch: Int
    var roster: [Member]
    /// Every item, as an upsert.
    var items: [ItemChange] = []
    /// The deletions still kept.
    var tombstones: [ItemChange] = []
    var weddingDate: WeddingDateValue?
    /// An older app's single list of both, still read.
    var changes: [ItemChange]?

    var allChanges: [ItemChange] { items + tombstones + (changes ?? []) }

    init(group: GroupRecord, epoch: Int, roster: [Member], changes: [ItemChange], weddingDate: WeddingDateValue?) {
        self.group = group
        self.epoch = epoch
        self.roster = roster
        items = changes.filter { !$0.isDelete }
        tombstones = changes.filter(\.isDelete)
        self.weddingDate = weddingDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        group = try c.decode(GroupRecord.self, forKey: .group)
        epoch = try c.decode(Int.self, forKey: .epoch)
        roster = try c.decode([Member].self, forKey: .roster)
        items = try c.decodeIfPresent([ItemChange].self, forKey: .items) ?? []
        tombstones = try c.decodeIfPresent([ItemChange].self, forKey: .tombstones) ?? []
        weddingDate = try c.decodeIfPresent(WeddingDateValue.self, forKey: .weddingDate)
        changes = try c.decodeIfPresent([ItemChange].self, forKey: .changes)
    }
}

/// A partner restored a team cloud backup: everyone loads cloud `version` (SRS R11.7f).
nonisolated struct RestorePayload: Codable, Equatable, Sendable {
    /// e.g. "2026-12-17", to show.
    var day: String
    var version: Int64
}

/// An invite opened or closed, so it counts toward the role limits (SRS R11.1b).
nonisolated struct InvitePayload: Codable, Equatable, Sendable {
    static let open = "open", closed = "closed"
    var state: String
    /// HKDF(S, "rockgel/invite/id").
    var id: String
    var role: TeamRole
    var vendorId: String?
    /// Milliseconds since 1970.
    var expiresAt: Int64
}

/// A new group secret after a member was removed, sent to each remaining
/// member's inbox (SRS R11.6f).
nonisolated struct RekeyPayload: Codable, Equatable, Sendable {
    var secret: String
    var epoch: Int
    var roster: [Member]
    /// The reader id registered on the new group mailbox for each of the
    /// recipient's devices, by device id.
    var readers: [String: String] = [:]
}

nonisolated struct SealedRekey: Codable, Equatable, Sendable {
    var member: String
    var sealed: String
}

/// Every remaining member's rekey, for passing on over Wi-Fi (SRS R13.5c).
nonisolated struct RekeyBundlePayload: Codable, Equatable, Sendable {
    var epoch: Int
    var rekeys: [SealedRekey]
}

/// A partner keeps online sync on for 30 more days (SRS R11.4f).
nonisolated struct SyncExtendPayload: Codable, Equatable, Sendable {
    var stamp: Stamp
}

/// What a team message carries ("Message types").
nonisolated enum Payload: Equatable, Sendable {
    case changes(ChangesPayload)
    case roster(RosterPayload)
    case snapshot(SnapshotPayload)
    case restore(RestorePayload)
    case invite(InvitePayload)
    case syncExtend(SyncExtendPayload)
    case rekey(RekeyPayload)
    case rekeyBundle(RekeyBundlePayload)

    var type: String {
        switch self {
        case .changes: "changes"
        case .roster: "roster"
        case .snapshot: "snapshot"
        case .restore: "restore"
        case .invite: "invite"
        case .syncExtend: "sync-extend"
        case .rekey: "rekey"
        case .rekeyBundle: "rekey-bundle"
        }
    }

    /// The payload's JSON, with its "type".
    func encoded() throws -> Data {
        let body: JSONValue
        switch self {
        case .changes(let p): body = try GroupJSON.value(p)
        case .roster(let p): body = try GroupJSON.value(p)
        case .snapshot(let p): body = try GroupJSON.value(p)
        case .restore(let p): body = try GroupJSON.value(p)
        case .invite(let p): body = try GroupJSON.value(p)
        case .syncExtend(let p): body = try GroupJSON.value(p)
        case .rekey(let p): body = try GroupJSON.value(p)
        case .rekeyBundle(let p): body = try GroupJSON.value(p)
        }
        var object = body.objectValue ?? [:]
        object["type"] = .string(type)
        return try GroupJSON.encode(JSONValue.object(object))
    }

    /// Reads a payload. Nil for a type this app doesn't know, which a newer app may send.
    ///
    /// - Throws: `GroupCrypto.ProtocolError.malformed` if it isn't JSON or a known type is malformed.
    static func decode(_ data: Data) throws -> Payload? {
        guard let object = try? JSONDecoder().decode([String: JSONValue].self, from: data),
              let type = object["type"]?.stringValue
        else { throw GroupCrypto.ProtocolError.malformed }
        do {
            switch type {
            case "changes": return .changes(try GroupJSON.decode(data))
            case "roster": return .roster(try GroupJSON.decode(data))
            case "snapshot": return .snapshot(try GroupJSON.decode(data))
            case "restore": return .restore(try GroupJSON.decode(data))
            case "invite": return .invite(try GroupJSON.decode(data))
            case "sync-extend": return .syncExtend(try GroupJSON.decode(data))
            case "rekey": return .rekey(try GroupJSON.decode(data))
            case "rekey-bundle": return .rekeyBundle(try GroupJSON.decode(data))
            default: return nil
            }
        } catch {
            throw GroupCrypto.ProtocolError.malformed
        }
    }
}

// MARK: Joining

/// What a joining device sends, encrypted with the invite key ("The request").
nonisolated struct JoinRequest: Codable, Equatable, Sendable {
    var name: String
    var memberId: String
    var identitySigningPub: String
    var identityAgreementPub: String
    var accountId: String?
    var deviceKeyHash: String?
    var device: MemberDevice?
    var inboxId: String?
    var inboxSendKey: String?
}

/// The welcome, sealed to the joiner's agreement key ("The answer").
nonisolated struct Welcome: Codable, Equatable, Sendable {
    var role: TeamRole
    var group: GroupRecord
    var server: String?
    /// `G`, for a partner, coordinator or viewer.
    var secret: String?
    var epoch: Int = 1
    var roster: [Member] = []
    /// The reader id the inviter registered for the joiner on the group mailbox.
    var reader: String?

    init(role: TeamRole, group: GroupRecord, server: String?, secret: String?, epoch: Int,
         roster: [Member], reader: String?) {
        self.role = role
        self.group = group
        self.server = server
        self.secret = secret
        self.epoch = epoch
        self.roster = roster
        self.reader = reader
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(TeamRole.self, forKey: .role)
        group = try c.decode(GroupRecord.self, forKey: .group)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        secret = try c.decodeIfPresent(String.self, forKey: .secret)
        epoch = try c.decodeIfPresent(Int.self, forKey: .epoch) ?? 1
        roster = try c.decodeIfPresent([Member].self, forKey: .roster) ?? []
        reader = try c.decodeIfPresent(String.self, forKey: .reader)
    }
}

/// JSON as the protocol writes it: no escaped slashes, nil fields left out.
nonisolated enum GroupJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// - Throws: `GroupCrypto.ProtocolError.malformed` if it isn't one.
    static func decode<T: Decodable>(_ data: Data, as type: T.Type = T.self) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GroupCrypto.ProtocolError.malformed
        }
    }

    static func value<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: encode(value))
    }

    static func convert<T: Decodable>(_ value: JSONValue, to type: T.Type = T.self) throws -> T {
        try decode(encode(value), as: type)
    }
}
