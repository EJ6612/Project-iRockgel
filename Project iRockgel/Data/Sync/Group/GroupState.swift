//
//  GroupState.swift
//  Project iRockgel
//

import Foundation
import Security

/// Why this phone is no longer in its team.
nonisolated enum EndReason: String, Codable, Sendable {
    /// A partner removed this member.
    case removed
    /// The team's data was deleted from the server.
    case gone
    /// This device was signed out of its account.
    case signedOut
    /// The member left, here or on another device.
    case left
}

/// An invite open somewhere in the team, counted toward the role limits (SRS R11.1b).
nonisolated struct OpenInvite: Codable, Equatable, Sendable {
    var id: String
    var role: TeamRole
    var vendorId: String?
    /// Milliseconds since 1970.
    var expiresAt: Int64
}

/// One of this phone's own invites.
nonisolated struct MyInvite: Codable, Equatable, Sendable, Identifiable {
    /// `S`, base64url.
    var secret: String
    var role: TeamRole
    var expiresAt: Int64
    var vendorId: String?
    /// The reader registered for the joiner, once approving started.
    var reader: String?
    /// The sealed welcome, once made, so a repeat sends the same bytes.
    var welcome: String?
    /// The new member, once the server has the approval.
    var member: Member?

    var inviteSecret: InviteSecret { InviteSecret(bytes: (try? GroupCrypto.unb64(secret)) ?? Data()) }
    /// The invite id, as `invite` messages name it.
    var id: String { GroupCrypto.b64(inviteSecret.id) }
}

/// A join waiting for the inviter to answer.
nonisolated struct PendingJoin: Codable, Equatable, Sendable {
    var server: String
    var secret: String
    var role: TeamRole
    var name: String
    var myId: String
    var deviceId: String
    var signingPrivate: String
    var signingPublic: String
    var agreementPrivate: String
    var agreementPublic: String
    var deviceSigningPrivate: String
    var deviceSigningPublic: String
    var accountId: String?
    var deviceSecret: String
    var inboxSecret: String
    var inboxReader: String
    /// The encrypted join request, base64url, sent again as it is.
    var request: String
    /// The 6-digit code to compare (SRS R11.2d).
    var code: String

    var inviteSecret: InviteSecret { InviteSecret(bytes: (try? GroupCrypto.unb64(secret)) ?? Data()) }
}

/// Everything this phone keeps about its team. Kept in the Keychain, on this
/// phone only (`GroupStore`). Binary values are base64url.
nonisolated struct GroupState: Codable, Equatable, Sendable {
    var group: GroupRecord
    var myId: String
    var deviceId: String
    var role: TeamRole
    /// The member's identity keys.
    var signingPrivate: String
    var signingPublic: String
    var agreementPrivate: String
    var agreementPublic: String
    /// This device's signing keys; a viewer's are the identity keys.
    var deviceSigningPrivate: String
    var deviceSigningPublic: String
    var accountId: String?
    var deviceSecret: String
    var inboxSecret: String
    var groupSecret: String?
    var epoch: Int = 1
    var roster: [Member] = []
    var groupReader: String?
    var inboxReader: String?
    var groupAfter: Int64 = 0
    var inboxAfter: Int64 = 0
    /// This phone's change number already put in the outbox.
    var sentUpToSeq: Int64 = 0
    var weddingDateSent: Int64 = 0
    var invites: [OpenInvite] = []
    var myInvites: [MyInvite] = []
    var lastSyncAt: Int64 = 0
    /// Members who said they're leaving.
    var left: [String] = []
    /// False on a device that signed in to an account already in the team,
    /// until it has told the team.
    var deviceAnnounced = true
    var inKeyring = false
    var removed = false
    var endReason: EndReason?
    var cloudVersion: Int64 = 0
    var cloudPending = false
    var cloudToLoad = false
    var restoredDay: String?
    /// The newest stamp applied from the team, for the Wi-Fi hello.
    var lastSeen: Stamp?
    /// Moved to a new group secret; the rest of moving happens online.
    var rekeyFollowUp = false
    /// The previous epoch's secret, still looked for over Wi-Fi until `previousUntil`.
    var previousSecret: String?
    var previousUntil: Int64 = 0

    init(group: GroupRecord, myId: String, deviceId: String, role: TeamRole, signingPrivate: String,
         signingPublic: String, agreementPrivate: String, agreementPublic: String, deviceSigningPrivate: String,
         deviceSigningPublic: String, accountId: String?, deviceSecret: String, inboxSecret: String,
         groupSecret: String?) {
        self.group = group
        self.myId = myId
        self.deviceId = deviceId
        self.role = role
        self.signingPrivate = signingPrivate
        self.signingPublic = signingPublic
        self.agreementPrivate = agreementPrivate
        self.agreementPublic = agreementPublic
        self.deviceSigningPrivate = deviceSigningPrivate
        self.deviceSigningPublic = deviceSigningPublic
        self.accountId = accountId
        self.deviceSecret = deviceSecret
        self.inboxSecret = inboxSecret
        self.groupSecret = groupSecret
    }

    var device: DeviceSecret? { (try? GroupCrypto.unb64(deviceSecret)).map(DeviceSecret.init(bytes:)) }
    var inbox: InboxSecret? { (try? GroupCrypto.unb64(inboxSecret)).map(InboxSecret.init(bytes:)) }
    var secret: GroupSecret? { groupSecret.flatMap { try? GroupCrypto.unb64($0) }.map(GroupSecret.init(bytes:)) }

    var signer: Signer {
        Signer(memberID: myId, deviceID: deviceId,
               signingKey: (try? GroupCrypto.unb64(deviceSigningPrivate)) ?? Data())
    }

    func member(_ id: String) -> Member? { roster.first { $0.id == id } }
    var me: Member? { member(myId) }

    /// The other partner, for "Paired with [name]" (SRS R11.5a).
    var otherPartner: Member? { roster.first { $0.role == .partner && $0.id != myId } }

    /// Open invites that haven't expired.
    func liveInvites(now: Int64) -> [OpenInvite] { invites.filter { $0.expiresAt > now } }

    /// This team as the account's keyring keeps it.
    var keyringTeam: KeyringTeam {
        KeyringTeam(group: group, server: group.server, role: role, memberId: myId, secret: groupSecret, epoch: epoch)
    }
}

/// One team in an account's keyring.
nonisolated struct KeyringTeam: Codable, Equatable, Sendable {
    var group: GroupRecord
    var server: String?
    var role: TeamRole
    var memberId: String
    var secret: String?
    var epoch: Int = 1
}

nonisolated extension Keyring {
    /// The team on `server` with member id `memberID`, if the keyring has it.
    func team(server: String?, memberID: String) -> KeyringTeam? {
        teams.lazy.compactMap { try? GroupJSON.convert($0, to: KeyringTeam.self) }
            .first { $0.server == server && $0.memberId == memberID }
    }

    /// The first team on `server`.
    func firstTeam(server: String) -> KeyringTeam? {
        teams.lazy.compactMap { try? GroupJSON.convert($0, to: KeyringTeam.self) }.first { $0.server == server }
    }

    /// Adds or updates `team`, keeping fields this app doesn't know (earlier
    /// secrets, vendor secrets). One at a later epoch is kept as it is.
    func with(_ team: KeyringTeam) -> Keyring {
        var fields = self.fields
        var teams = self.teams
        let index = teams.firstIndex { value in
            let object = value.objectValue
            return object?["server"]?.stringValue == team.server && object?["memberId"]?.stringValue == team.memberId
        }
        var object = index.flatMap { teams[$0].objectValue } ?? [:]
        if let index, let current = try? GroupJSON.convert(teams[index], to: KeyringTeam.self),
           current.epoch > team.epoch {
            return self
        }
        for (key, value) in (try? GroupJSON.value(team))?.objectValue ?? [:] { object[key] = value }
        if team.secret == nil { object["secret"] = nil }
        if let index { teams[index] = .object(object) } else { teams.append(.object(object)) }
        fields["teams"] = .array(teams)
        return Keyring(fields: fields)
    }

    func without(server: String?, memberID: String) -> Keyring {
        var fields = self.fields
        fields["teams"] = .array(teams.filter { value in
            let object = value.objectValue
            return !(object?["server"]?.stringValue == server && object?["memberId"]?.stringValue == memberID)
        })
        return Keyring(fields: fields)
    }
}

/// Keeps this phone's team and any join waiting for an answer in the
/// Keychain: readable once the phone has been unlocked, never copied to
/// another device or a backup (SRS R14.3).
nonisolated enum GroupStore {
    private static let service = "dev.ej6612.rockgel.team"

    private static func query(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private static func read<T: Decodable>(_ account: String, as type: T.Type) -> T? {
        var query = query(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    @discardableResult
    private static func write<T: Encodable>(_ account: String, _ value: T?) -> Bool {
        SecItemDelete(query(account) as CFDictionary)
        guard let value else { return true }
        guard let data = try? JSONEncoder().encode(value) else { return false }
        var item = query(account)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func group() -> GroupState? { read("group", as: GroupState.self) }
    @discardableResult static func save(_ state: GroupState?) -> Bool { write("group", state) }
    static func pendingJoin() -> PendingJoin? { read("join", as: PendingJoin.self) }
    @discardableResult static func save(_ join: PendingJoin?) -> Bool { write("join", join) }
}
