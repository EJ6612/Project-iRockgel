//
//  GroupMessages.swift
//  Project iRockgel
//

import Foundation

// The JSON that group sync's phones exchange (docs/sync-protocol.md,
// "Message types"), the same as the Android app's GroupMessages.kt. Binary
// values are unpadded base64url. Unknown fields are ignored, and a message
// of an unknown type is skipped, so a newer app can add to them.

/// Encoding and decoding every group sync message.
nonisolated enum GroupJSON {
    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    /// - Throws: `GroupProtocolError` if `data` isn't a valid message of that kind.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw GroupProtocolError.invalid("Bad message")
        }
    }
}

/// Any JSON value, for the parts of a message this app passes on or reads
/// later: an item's row, a roster change's member.
nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not JSON")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// The text, if this is a string.
    var stringValue: String? {
        if case .string(let text) = self { return text }
        return nil
    }

    /// `value` as JSON.
    static func from<T: Encodable>(_ value: T) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: GroupJSON.encode(value))
    }

    /// This JSON read as a `T`.
    func decoded<T: Decodable>(as type: T.Type) throws -> T {
        try GroupJSON.decode(type, from: GroupJSON.encode(self))
    }
}

/// A member's role in the group (SRS R11.1a).
nonisolated enum Role: String, Codable, Sendable, CaseIterable {
    case partner
    case coordinator
    case viewer
    case vendor

    /// Partners and the Day-of Coordinator edit the plan; viewers and
    /// vendors only read it (SRS R11.1d).
    var canEdit: Bool { self == .partner || self == .coordinator }

    /// The order roles are listed in.
    var sortOrder: Int {
        switch self {
        case .partner: 0
        case .coordinator: 1
        case .viewer: 2
        case .vendor: 3
        }
    }

    /// The role's name, e.g. "Day-of Coordinator".
    var title: String {
        switch self {
        case .partner: "Partner"
        case .coordinator: "Day-of Coordinator"
        case .viewer: "Viewer"
        case .vendor: "Vendor"
        }
    }
}

/// The group's sync method, fixed when it is created (SRS R11.1e).
nonisolated enum SyncMethod: String, Codable, Sendable {
    /// Online sync through the server, with Wi-Fi sync as a backup.
    case serverFirst = "server"
    /// Wi-Fi sync only; never uses a server.
    case wifiOnly = "wifi"
}

/// The group record, carried by every welcome and snapshot. Nothing can
/// change it once the group exists.
nonisolated struct GroupRecord: Codable, Equatable, Sendable {
    var method: SyncMethod
    /// The group's server; nil for a Wi-Fi-only group.
    var server: String?
    /// Milliseconds since 1970.
    var createdAt: Int64
}

/// One entry of the roster, the group's member list ("The roster").
nonisolated struct Member: Codable, Equatable, Sendable, Identifiable {
    /// The member id, 16 bytes.
    var id: String
    var role: Role
    var name: String
    /// The identity ECDSA P-256 public key, X.509 DER.
    var signingPub: String
    /// The identity ECDH P-256 public key, X.509 DER.
    var agreementPub: String
    /// Its devices; for a member with no account, one device whose id is
    /// the member id and whose key is the identity key.
    var devices: [MemberDevice]
    /// Its account on the server (partners, coordinator, vendors).
    var accountId: String?
    /// SHA-256 of a viewer's device key.
    var deviceKeyHash: String?
    var inboxId: String?
    /// Lets other members send to the inbox, for the current epoch.
    var inboxSendKey: String?
    /// For a vendor account, the vendor in Vendors it is linked to (SRS R11.3a).
    var vendorId: String?

    init(
        id: String, role: Role, name: String, signingPub: String, agreementPub: String,
        devices: [MemberDevice] = [], accountId: String? = nil, deviceKeyHash: String? = nil,
        inboxId: String? = nil, inboxSendKey: String? = nil, vendorId: String? = nil
    ) {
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

    private enum CodingKeys: String, CodingKey {
        case id, role, name, signingPub, agreementPub, devices, accountId, deviceKeyHash, inboxId, inboxSendKey, vendorId
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        role = try c.decode(Role.self, forKey: .role)
        name = try c.decode(String.self, forKey: .name)
        signingPub = try c.decode(String.self, forKey: .signingPub)
        agreementPub = try c.decode(String.self, forKey: .agreementPub)
        devices = try c.decodeIfPresent([MemberDevice].self, forKey: .devices) ?? []
        accountId = try c.decodeIfPresent(String.self, forKey: .accountId)
        deviceKeyHash = try c.decodeIfPresent(String.self, forKey: .deviceKeyHash)
        inboxId = try c.decodeIfPresent(String.self, forKey: .inboxId)
        inboxSendKey = try c.decodeIfPresent(String.self, forKey: .inboxSendKey)
        vendorId = try c.decodeIfPresent(String.self, forKey: .vendorId)
    }

    func device(_ id: String) -> MemberDevice? {
        devices.first { $0.id == id }
    }

    /// The signing key of device `deviceID`, if it is one of this member's
    /// and is vouched for: by a certificate made with the member's identity
    /// key, or, with no certificate, by being the member's own single device.
    func deviceSigningKey(_ deviceID: String) -> Data? {
        guard let device = device(deviceID), device.isValid(for: self) else { return nil }
        return try? GroupCrypto.unb64(device.signingPub)
    }
}

/// One of a member's devices ("Device ids, keys and certificates").
nonisolated struct MemberDevice: Codable, Equatable, Sendable {
    var id: String
    var signingPub: String
    /// The certificate's exact JSON bytes, base64url (`DeviceCert`).
    var cert: String?
    /// ECDSA(identity signing key, "rockgel/device-cert/v1" || cert bytes), base64url.
    var certSig: String?

    init(id: String, signingPub: String, cert: String? = nil, certSig: String? = nil) {
        self.id = id
        self.signingPub = signingPub
        self.cert = cert
        self.certSig = certSig
    }

    /// True if `member`'s identity key vouches for this device.
    func isValid(for member: Member) -> Bool {
        guard let cert, let certSig else {
            return id == member.id && signingPub == member.signingPub
        }
        guard let bytes = try? GroupCrypto.unb64(cert),
              let parsed = try? GroupJSON.decode(DeviceCert.self, from: bytes),
              parsed.member == member.id, parsed.device == id, parsed.signingPub == signingPub,
              let identity = try? GroupCrypto.unb64(member.signingPub),
              let signature = try? GroupCrypto.unb64(certSig)
        else { return false }
        return GroupCrypto.verify(publicDER: identity, data: DeviceCert.label + bytes, signature: signature)
    }

    /// A device of `memberID`, with a certificate signed by the member's identity key.
    static func certified(
        memberID: String, deviceID: String, signingPub: String, identityPrivateDER: Data, issued: Int64
    ) throws -> MemberDevice {
        let cert = try GroupJSON.encode(DeviceCert(member: memberID, device: deviceID, signingPub: signingPub, issued: issued))
        let signature = try GroupCrypto.sign(privateDER: identityPrivateDER, data: DeviceCert.label + cert)
        return MemberDevice(id: deviceID, signingPub: signingPub, cert: GroupCrypto.b64(cert), certSig: GroupCrypto.b64(signature))
    }
}

/// A device certificate: ties device `device` and its signing key to member `member`.
nonisolated struct DeviceCert: Codable, Equatable, Sendable {
    static let label = Data("rockgel/device-cert/v1".utf8)

    var member: String
    var device: String
    var signingPub: String
    /// Milliseconds since 1970.
    var issued: Int64
}

/// A hybrid logical clock stamp, `[wallMillis, counter, deviceId]` on the
/// wire, compared in that order ("Changes and conflicts"). The larger stamp
/// wins, so every phone keeps the same version of an item (SRS R11.4e).
nonisolated struct Stamp: Codable, Equatable, Comparable, Sendable {
    var wallMillis: Int64
    var counter: Int64
    var deviceID: String

    init(wallMillis: Int64, counter: Int64 = 0, deviceID: String) {
        self.wallMillis = wallMillis
        self.counter = counter
        self.deviceID = deviceID
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        wallMillis = try c.decode(Int64.self)
        counter = try c.decode(Int64.self)
        deviceID = try c.decode(String.self)
        guard c.isAtEnd else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "A stamp has 3 parts")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        try c.encode(wallMillis)
        try c.encode(counter)
        try c.encode(deviceID)
    }

    static func < (lhs: Stamp, rhs: Stamp) -> Bool {
        (lhs.wallMillis, lhs.counter, lhs.deviceID) < (rhs.wallMillis, rhs.counter, rhs.deviceID)
    }
}

/// One item's latest state.
nonisolated struct ItemChange: Codable, Equatable, Sendable {
    static let upsert = "upsert"
    static let delete = "delete"

    /// "upsert" with the complete `row`, or "delete".
    var op: String
    /// The item's type, e.g. "events".
    var table: String
    /// Its id, or its columns joined with "|" for a link or a checklist date.
    var key: String
    var stamp: Stamp
    /// Its fields, in the backup format; nil for a delete.
    var row: [String: JSONValue]?

    var deleted: Bool { op == Self.delete }
}

/// The wedding date and when it last changed (SRS R11.4e).
nonisolated struct WeddingDateValue: Codable, Equatable, Sendable {
    /// ISO, e.g. "2027-04-17".
    var date: String?
    var stamp: Stamp
}

// MARK: - Payloads

/// What a group message carries ("Message types").
nonisolated enum GroupPayload: Sendable {
    case changes(ChangesPayload)
    case roster(RosterPayload)
    case snapshot(SnapshotPayload)
    case invite(InvitePayload)
    case syncExtend(SyncExtendPayload)
    case rekey(RekeyPayload)
    case rekeyBundle(RekeyBundlePayload)
    case restore(RestorePayload)

    private struct TypeOnly: Decodable {
        var type: String?
    }

    /// Reads a payload. Nil for a type this app doesn't know, which a newer
    /// app may send; the message is then skipped.
    ///
    /// - Throws: `GroupProtocolError` if it isn't valid JSON or a known type is malformed.
    static func decode(_ data: Data) throws -> GroupPayload? {
        guard let type = try GroupJSON.decode(TypeOnly.self, from: data).type else {
            throw GroupProtocolError.invalid("No type")
        }
        switch type {
        case ChangesPayload.type: return .changes(try GroupJSON.decode(ChangesPayload.self, from: data))
        case RosterPayload.type: return .roster(try GroupJSON.decode(RosterPayload.self, from: data))
        case SnapshotPayload.type: return .snapshot(try GroupJSON.decode(SnapshotPayload.self, from: data))
        case InvitePayload.type: return .invite(try GroupJSON.decode(InvitePayload.self, from: data))
        case SyncExtendPayload.type: return .syncExtend(try GroupJSON.decode(SyncExtendPayload.self, from: data))
        case RekeyPayload.type: return .rekey(try GroupJSON.decode(RekeyPayload.self, from: data))
        case RekeyBundlePayload.type: return .rekeyBundle(try GroupJSON.decode(RekeyBundlePayload.self, from: data))
        case RestorePayload.type: return .restore(try GroupJSON.decode(RestorePayload.self, from: data))
        default: return nil
        }
    }

    /// The payload as UTF-8 JSON, with its "type".
    func encoded() throws -> Data {
        switch self {
        case .changes(let payload): return try GroupJSON.encode(payload)
        case .roster(let payload): return try GroupJSON.encode(payload)
        case .snapshot(let payload): return try GroupJSON.encode(payload)
        case .invite(let payload): return try GroupJSON.encode(payload)
        case .syncExtend(let payload): return try GroupJSON.encode(payload)
        case .rekey(let payload): return try GroupJSON.encode(payload)
        case .rekeyBundle(let payload): return try GroupJSON.encode(payload)
        case .restore(let payload): return try GroupJSON.encode(payload)
        }
    }
}

/// The coding key every payload writes its type under.
nonisolated private struct TypeKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    static let type = TypeKey(stringValue: "type")
}

nonisolated private func encodeType(_ type: String, to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: TypeKey.self)
    try container.encode(type, forKey: .type)
}

/// A batch of item changes, and the wedding date if it changed.
nonisolated struct ChangesPayload: Codable, Equatable, Sendable {
    static let type = "changes"

    var changes: [ItemChange]
    var weddingDate: WeddingDateValue?

    init(changes: [ItemChange] = [], weddingDate: WeddingDateValue? = nil) {
        self.changes = changes
        self.weddingDate = weddingDate
    }

    private enum CodingKeys: String, CodingKey { case changes, weddingDate }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        changes = try c.decodeIfPresent([ItemChange].self, forKey: .changes) ?? []
        weddingDate = try c.decodeIfPresent(WeddingDateValue.self, forKey: .weddingDate)
    }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(changes, forKey: .changes)
        try c.encodeIfPresent(weddingDate, forKey: .weddingDate)
    }
}

/// A roster change ("The roster").
nonisolated struct RosterPayload: Codable, Equatable, Sendable {
    static let type = "roster"
    static let add = "add"
    static let update = "update"
    static let remove = "remove"
    static let deviceAdd = "device-add"
    static let deviceRemove = "device-remove"

    /// "add", "update", "remove", "device-add" or "device-remove".
    var action: String
    /// The member, for "add", "update" and "remove"; the member id for the device changes.
    var member: JSONValue
    /// For "device-add", the new device; for "device-remove", its id.
    var device: JSONValue?

    init(action: String, member: JSONValue, device: JSONValue? = nil) {
        self.action = action
        self.member = member
        self.device = device
    }

    private enum CodingKeys: String, CodingKey { case action, member, device }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(action, forKey: .action)
        try c.encode(member, forKey: .member)
        try c.encodeIfPresent(device, forKey: .device)
    }

    var memberEntry: Member? { try? member.decoded(as: Member.self) }
    var memberID: String? { member.stringValue }
    var addedDevice: MemberDevice? { try? device?.decoded(as: MemberDevice.self) }
    var removedDeviceID: String? { device?.stringValue }

    static func of(_ action: String, _ member: Member) throws -> RosterPayload {
        RosterPayload(action: action, member: try JSONValue.from(member))
    }

    static func addDevice(memberID: String, device: MemberDevice) throws -> RosterPayload {
        RosterPayload(action: Self.deviceAdd, member: .string(memberID), device: try JSONValue.from(device))
    }

    static func removeDevice(memberID: String, deviceID: String) -> RosterPayload {
        RosterPayload(action: Self.deviceRemove, member: .string(memberID), device: .string(deviceID))
    }
}

/// The whole plan and roster: the team cloud's content (SRS R11.7), and
/// sent over Wi-Fi to a member that has been away a long time (SRS R13.4).
nonisolated struct SnapshotPayload: Codable, Equatable, Sendable {
    static let type = "snapshot"

    var group: GroupRecord
    var epoch: Int
    var roster: [Member]
    /// Every item, as an `upsert`.
    var items: [ItemChange]
    /// The deletions still kept, as a `delete`.
    var tombstones: [ItemChange]
    var weddingDate: WeddingDateValue?
    /// An older app's single list of both, still read.
    var changes: [ItemChange]?

    init(
        group: GroupRecord, epoch: Int, roster: [Member], items: [ItemChange] = [], tombstones: [ItemChange] = [],
        weddingDate: WeddingDateValue?, changes: [ItemChange]? = nil
    ) {
        self.group = group
        self.epoch = epoch
        self.roster = roster
        self.items = items
        self.tombstones = tombstones
        self.weddingDate = weddingDate
        self.changes = changes
    }

    /// A snapshot of `changes`, split into items and tombstones.
    static func of(
        group: GroupRecord, epoch: Int, roster: [Member], changes: [ItemChange], weddingDate: WeddingDateValue?
    ) -> SnapshotPayload {
        SnapshotPayload(
            group: group, epoch: epoch, roster: roster,
            items: changes.filter { !$0.deleted }, tombstones: changes.filter(\.deleted),
            weddingDate: weddingDate
        )
    }

    /// Every item and tombstone.
    var allChanges: [ItemChange] { items + tombstones + (changes ?? []) }

    private enum CodingKeys: String, CodingKey { case group, epoch, roster, items, tombstones, weddingDate, changes }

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

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(group, forKey: .group)
        try c.encode(epoch, forKey: .epoch)
        try c.encode(roster, forKey: .roster)
        try c.encode(items, forKey: .items)
        try c.encode(tombstones, forKey: .tombstones)
        try c.encodeIfPresent(weddingDate, forKey: .weddingDate)
        try c.encodeIfPresent(changes, forKey: .changes)
    }
}

/// A partner restored a team cloud backup (SRS R11.7f): every member loads
/// team cloud `version`, which replaces their plan.
nonisolated struct RestorePayload: Codable, Equatable, Sendable {
    static let type = "restore"

    /// The backup's day, e.g. "2026-12-17", to show.
    var day: String
    var version: Int64

    init(day: String, version: Int64) {
        self.day = day
        self.version = version
    }

    private enum CodingKeys: String, CodingKey { case day, version }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(day, forKey: .day)
        try c.encode(version, forKey: .version)
    }
}

/// An invite opened or closed, so it counts toward the role limits (SRS R11.1b).
nonisolated struct InvitePayload: Codable, Equatable, Sendable {
    static let type = "invite"
    static let open = "open"
    static let closed = "closed"

    /// "open" or "closed".
    var state: String
    /// The invite id, HKDF(S, "rockgel/invite/id").
    var id: String
    var role: Role
    var vendorId: String?
    /// Milliseconds since 1970.
    var expiresAt: Int64

    init(state: String, id: String, role: Role, vendorId: String? = nil, expiresAt: Int64) {
        self.state = state
        self.id = id
        self.role = role
        self.vendorId = vendorId
        self.expiresAt = expiresAt
    }

    private enum CodingKeys: String, CodingKey { case state, id, role, vendorId, expiresAt }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(state, forKey: .state)
        try c.encode(id, forKey: .id)
        try c.encode(role, forKey: .role)
        try c.encodeIfPresent(vendorId, forKey: .vendorId)
        try c.encode(expiresAt, forKey: .expiresAt)
    }
}

/// A new group secret after a member was removed (SRS R11.6f), sent to each
/// remaining member's inbox, signed by the remover.
nonisolated struct RekeyPayload: Codable, Equatable, Sendable {
    static let type = "rekey"

    /// `G'`, base64url.
    var secret: String
    var epoch: Int
    var roster: [Member]
    /// The reader id registered on the new group mailbox for each of the
    /// recipient's devices, by device id.
    var readers: [String: String]

    init(secret: String, epoch: Int, roster: [Member], readers: [String: String] = [:]) {
        self.secret = secret
        self.epoch = epoch
        self.roster = roster
        self.readers = readers
    }

    private enum CodingKeys: String, CodingKey { case secret, epoch, roster, readers }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        secret = try c.decode(String.self, forKey: .secret)
        epoch = try c.decode(Int.self, forKey: .epoch)
        roster = try c.decode([Member].self, forKey: .roster)
        readers = try c.decodeIfPresent([String: String].self, forKey: .readers) ?? [:]
    }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(secret, forKey: .secret)
        try c.encode(epoch, forKey: .epoch)
        try c.encode(roster, forKey: .roster)
        try c.encode(readers, forKey: .readers)
    }
}

/// Every remaining member's `rekey`, kept for passing on over Wi-Fi (SRS R13.5c).
nonisolated struct RekeyBundlePayload: Codable, Equatable, Sendable {
    static let type = "rekey-bundle"

    var epoch: Int
    var rekeys: [SealedRekey]

    init(epoch: Int, rekeys: [SealedRekey]) {
        self.epoch = epoch
        self.rekeys = rekeys
    }

    private enum CodingKeys: String, CodingKey { case epoch, rekeys }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(epoch, forKey: .epoch)
        try c.encode(rekeys, forKey: .rekeys)
    }
}

/// The inbox message sent to `member`, base64url.
nonisolated struct SealedRekey: Codable, Equatable, Sendable {
    var member: String
    var sealed: String
}

/// A partner's choice to keep online sync on for 30 more days (SRS R11.4f).
nonisolated struct SyncExtendPayload: Codable, Equatable, Sendable {
    static let type = "sync-extend"

    var stamp: Stamp

    init(stamp: Stamp) {
        self.stamp = stamp
    }

    private enum CodingKeys: String, CodingKey { case stamp }

    func encode(to encoder: Encoder) throws {
        try encodeType(Self.type, to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(stamp, forKey: .stamp)
    }
}

// MARK: - Joining

/// What a joining device sends, encrypted with the invite key
/// (docs/sync-protocol.md, "The request"). For an account, `accountId` and
/// `device`; for a viewer, `deviceKeyHash`. The device key itself never
/// leaves the device.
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
    var role: Role
    var group: GroupRecord
    var server: String?
    /// `G`, for a partner, coordinator or viewer.
    var secret: String?
    var epoch: Int
    /// The member list, the joiner included.
    var roster: [Member]
    /// The reader id the inviter registered for the joiner on the group mailbox.
    var reader: String?

    init(
        role: Role, group: GroupRecord, server: String?, secret: String?,
        epoch: Int, roster: [Member], reader: String?
    ) {
        self.role = role
        self.group = group
        self.server = server
        self.secret = secret
        self.epoch = epoch
        self.roster = roster
        self.reader = reader
    }

    private enum CodingKeys: String, CodingKey { case role, group, server, secret, epoch, roster, reader }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        role = try c.decode(Role.self, forKey: .role)
        group = try c.decode(GroupRecord.self, forKey: .group)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        secret = try c.decodeIfPresent(String.self, forKey: .secret)
        epoch = try c.decodeIfPresent(Int.self, forKey: .epoch) ?? 1
        roster = try c.decodeIfPresent([Member].self, forKey: .roster) ?? []
        reader = try c.decodeIfPresent(String.self, forKey: .reader)
    }
}

// MARK: - The keyring

/// An account's keyring (docs/sync-protocol.md, "The keyring"): everything
/// a newly signed-in device needs except the plan. Stored on the server
/// encrypted with the account key `A`, which the server never has.
nonisolated struct Keyring: Codable, Equatable, Sendable {
    var version: Int
    var identity: Identity
    /// `I`, which sets the account's personal inbox.
    var inboxSecret: String
    /// One entry per team the account is in; at most one for now (S10).
    var teams: [KeyringTeam]

    init(version: Int = 1, identity: Identity, inboxSecret: String, teams: [KeyringTeam] = []) {
        self.version = version
        self.identity = identity
        self.inboxSecret = inboxSecret
        self.teams = teams
    }

    private enum CodingKeys: String, CodingKey { case version, identity, inboxSecret, teams }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        identity = try c.decode(Identity.self, forKey: .identity)
        inboxSecret = try c.decode(String.self, forKey: .inboxSecret)
        teams = try c.decodeIfPresent([KeyringTeam].self, forKey: .teams) ?? []
    }

    var inbox: InboxSecret {
        get throws { try InboxSecret(GroupCrypto.unb64(inboxSecret, length: secretBytes)) }
    }

    /// The team on `server` with member id `memberID`, if the keyring has it.
    func team(server: String?, memberID: String) -> KeyringTeam? {
        teams.first { $0.server == server && $0.memberId == memberID }
    }

    /// Adds or replaces `team`. A team the keyring already holds at a later
    /// epoch (another device moved on first) is kept as it is.
    func withTeam(_ team: KeyringTeam) -> Keyring {
        if let current = self.team(server: team.server, memberID: team.memberId), current.epoch > team.epoch {
            return self
        }
        var copy = self
        copy.teams = teams.filter { !($0.server == team.server && $0.memberId == team.memberId) } + [team]
        return copy
    }

    func withoutTeam(server: String?, memberID: String) -> Keyring {
        var copy = self
        copy.teams = teams.filter { !($0.server == server && $0.memberId == memberID) }
        return copy
    }

    /// A new account's keyring: new identity keys and inbox secret. There is
    /// no backup key: the team's plan is in its team cloud (SRS R11.7).
    static func generate() -> Keyring {
        let signing = GroupCrypto.newKeyPair()
        let agreement = GroupCrypto.newKeyPair()
        return Keyring(
            identity: Identity(
                signingPrivate: GroupCrypto.b64(signing.privateDER),
                agreementPrivate: GroupCrypto.b64(agreement.privateDER),
                signingPub: GroupCrypto.b64(signing.publicDER),
                agreementPub: GroupCrypto.b64(agreement.publicDER)
            ),
            inboxSecret: GroupCrypto.b64(GroupCrypto.randomBytes(secretBytes))
        )
    }
}

/// A member's identity keys (PKCS#8 and X.509 DER, base64url).
nonisolated struct Identity: Codable, Equatable, Sendable {
    var signingPrivate: String
    var agreementPrivate: String
    var signingPub: String
    var agreementPub: String
}

/// One team in the keyring.
nonisolated struct KeyringTeam: Codable, Equatable, Sendable {
    var group: GroupRecord
    var server: String?
    var role: Role
    var memberId: String
    /// `G` for `epoch`; nil for a vendor.
    var secret: String?
    var epoch: Int
    /// On a partner's account, earlier group secrets with their epoch's
    /// roster, kept while a team cloud backup from that epoch exists, so it
    /// can still be restored (SRS R11.7g).
    var earlierSecrets: [EarlierSecret]
    /// Each vendor account's `V`, by its member id.
    var vendorSecrets: [String: String]

    init(
        group: GroupRecord, server: String?, role: Role, memberId: String,
        secret: String?, epoch: Int, earlierSecrets: [EarlierSecret] = [], vendorSecrets: [String: String] = [:]
    ) {
        self.group = group
        self.server = server
        self.role = role
        self.memberId = memberId
        self.secret = secret
        self.epoch = epoch
        self.earlierSecrets = earlierSecrets
        self.vendorSecrets = vendorSecrets
    }

    private enum CodingKeys: String, CodingKey { case group, server, role, memberId, secret, epoch, earlierSecrets, vendorSecrets }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        group = try c.decode(GroupRecord.self, forKey: .group)
        server = try c.decodeIfPresent(String.self, forKey: .server)
        role = try c.decode(Role.self, forKey: .role)
        memberId = try c.decode(String.self, forKey: .memberId)
        secret = try c.decodeIfPresent(String.self, forKey: .secret)
        epoch = try c.decodeIfPresent(Int.self, forKey: .epoch) ?? 1
        earlierSecrets = try c.decodeIfPresent([EarlierSecret].self, forKey: .earlierSecrets) ?? []
        vendorSecrets = try c.decodeIfPresent([String: String].self, forKey: .vendorSecrets) ?? [:]
    }
}

/// An earlier epoch's group secret and roster, for restoring a backup from it (SRS R11.7g).
nonisolated struct EarlierSecret: Codable, Equatable, Sendable {
    var epoch: Int
    var secret: String
    var roster: [Member]
}
