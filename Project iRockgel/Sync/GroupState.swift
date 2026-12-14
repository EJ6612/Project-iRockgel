//
//  GroupState.swift
//  Project iRockgel
//

import Foundation

/// Everything this device keeps about its sync group, kept in the Keychain
/// (it holds the group secret and private keys). Written only by this app,
/// so it uses Swift's own Codable form.
nonisolated struct GroupState: Codable, Equatable, Sendable {
    var group: GroupRecord
    /// The member id (16 bytes, base64url).
    var myId: String
    /// This device's id; for a member with no account (a viewer), the same as `myId`.
    var deviceId: String
    var role: Role
    /// The member's identity ECDSA private key, PKCS#8, base64url.
    var signingPrivate: String
    var signingPublic: String
    /// The member's identity ECDH private key.
    var agreementPrivate: String
    var agreementPublic: String
    /// This device's own signing key; for a viewer, the identity key.
    var deviceSigningPrivate: String
    var deviceSigningPublic: String
    /// The member's account, for partners and the coordinator; nil for a viewer.
    var accountId: String?
    /// `P`, whose device key is this device's server access.
    var deviceSecret: String?
    /// `I`, which sets the member's personal inbox.
    var inboxSecret: String?
    /// `G` for `epoch`.
    var groupSecret: String?
    var epoch = 1
    var roster: [Member] = []
    /// This device's reader id on the group mailbox.
    var groupReader: String?
    /// This device's reader id on the member's inbox.
    var inboxReader: String?
    /// The last group mailbox message handled.
    var groupAfter: Int64 = 0
    /// The last inbox message handled.
    var inboxAfter: Int64 = 0
    /// This device's own changes up to this change number have been sent.
    var sentUpToSeq: Int64 = 0
    /// The wedding date's change time last sent or received.
    var weddingDateSent: Int64 = 0
    /// The open invites, this phone's and other members' (SRS R11.1b).
    var invites: [OpenInvite] = []
    /// Invites this phone made, with their secrets.
    var myInvites: [MyInvite] = []
    /// When the last online sync finished, milliseconds since 1970.
    var lastSyncAt: Int64 = 0
    /// Members who said they are leaving, until a partner removes them.
    var left: [String] = []
    /// A removal this phone started and hasn't finished.
    var removal: PendingRemoval?
    /// False on a device that signed in to an account already in the team,
    /// until it has told the team ("Signing in on a new device").
    var deviceAnnounced = true
    /// The team is in the account's keyring.
    var inKeyring = false
    /// True once this device finds it is no longer in the group: it stops
    /// syncing. `endReason` says why.
    var removed = false
    var endReason: EndReason?

    var me: Member? { roster.first { $0.id == myId } }

    func member(_ id: String) -> Member? {
        roster.first { $0.id == id }
    }

    /// The other partner, shown as "Paired with [name]" (SRS R11.5a).
    var otherPartner: Member? {
        roster.first { $0.role == .partner && $0.id != myId }
    }

    var device: DeviceSecret? {
        deviceSecret.flatMap { try? DeviceSecret(GroupCrypto.unb64($0, length: secretBytes)) }
    }

    var inbox: InboxSecret? {
        inboxSecret.flatMap { try? InboxSecret(GroupCrypto.unb64($0, length: secretBytes)) }
    }

    var secret: GroupSecret? {
        groupSecret.flatMap { try? GroupSecret(GroupCrypto.unb64($0, length: secretBytes)) }
    }

    /// Signs what this device sends.
    var signer: Envelopes.Signer {
        get throws {
            Envelopes.Signer(
                memberID: try GroupCrypto.unb64(myId, length: idBytes),
                deviceID: try GroupCrypto.unb64(deviceId, length: idBytes),
                signingPrivateDER: try GroupCrypto.unb64(deviceSigningPrivate)
            )
        }
    }

    /// Open invites that haven't expired, as of `now`.
    func liveInvites(now: Int64) -> [OpenInvite] {
        invites.filter { $0.expiresAt > now }
    }

    /// True while a device signed in to an account already in a team waits
    /// for the plan from another phone (SRS R12.4b).
    var waitsForPlan: Bool { roster.isEmpty && accountId != nil && !removed }

    /// This team as the account's keyring holds it.
    var keyringTeam: KeyringTeam {
        KeyringTeam(group: group, server: group.server, role: role, memberId: myId, secret: groupSecret, epoch: epoch)
    }
}

/// Why a device stopped syncing with its team.
nonisolated enum EndReason: String, Codable, Sendable {
    /// A partner removed this member, or the member left on another device.
    case removed
    /// The group mailbox is gone (404) and no new secret came: this member
    /// was removed, or the team's data was deleted from the server (SRS
    /// R12.7e). The device can't tell which.
    case gone
    /// This device was signed out of its account (SRS R12.4e).
    case signedOut
    /// The member left on this device.
    case left
}

/// A removal in progress on the remover's phone ("Removing a member"). Every
/// step is saved as it is done, so a removal cut short carries on at the
/// next sync, with the same new secret.
nonisolated struct PendingRemoval: Codable, Equatable, Sendable {
    /// The member ids being removed.
    var removed: [String]
    /// `G` of the epoch being left, whose mailbox is deleted last.
    var oldSecret: String
    /// `G'`.
    var secret: String
    var epoch: Int
    /// The new member list.
    var roster: [Member]
    /// The reader id registered on the new mailbox for each remaining
    /// member's devices: by member id, then by device id.
    var readers: [String: [String: String]]
    /// The new mailbox exists, with grants and readers.
    var created = false
    /// The inbox messages sent so far, by member id, base64url.
    var rekeys: [String: String] = [:]
    /// This phone has moved to the new epoch.
    var switched = false
    /// The snapshot and rekey bundle are on the new mailbox.
    var announced = false
}

/// An open invite, counted toward the role limits until it closes or expires (SRS R11.1b).
nonisolated struct OpenInvite: Codable, Equatable, Sendable {
    var id: String
    var role: Role
    var vendorId: String?
    var expiresAt: Int64
}

/// An invite this phone made.
nonisolated struct MyInvite: Codable, Equatable, Sendable, Identifiable {
    /// `S`, base64url, so the link can be shown again.
    var secret: String
    var role: Role
    /// Milliseconds since 1970.
    var expiresAt: Int64
    var vendorId: String?
    /// The reader id registered for the joiner on the group mailbox.
    var reader: String?
    /// The sealed welcome once approving has started, kept so a lost answer
    /// can be repeated with the same bytes.
    var welcome: String?
    /// The new member, once the server has the approval; the rest of
    /// approving is then finished, or retried at the next sync.
    var member: Member?

    var inviteSecret: InviteSecret {
        get throws { try InviteSecret(GroupCrypto.unb64(secret, length: secretBytes)) }
    }

    var id: String {
        (try? GroupCrypto.b64(inviteSecret.id)) ?? secret
    }
}

/// A join in progress on the joining device, kept so it survives the app
/// closing while the inviter decides (SRS R11.2d).
nonisolated struct PendingJoin: Codable, Equatable, Sendable {
    var server: String
    var secret: String
    var role: Role
    var name: String
    var myId: String
    var deviceId: String
    var signingPrivate: String
    var signingPublic: String
    var agreementPrivate: String
    var agreementPublic: String
    var deviceSigningPrivate: String
    var deviceSigningPublic: String
    /// The joiner's account; nil for a viewer.
    var accountId: String?
    var deviceSecret: String
    var inboxSecret: String
    var inboxReader: String
    /// The exact encrypted join request bytes, base64url, so a repeat sends
    /// the same bytes and both phones keep the same code.
    var request: String
    var code: String

    var inviteSecret: InviteSecret {
        get throws { try InviteSecret(GroupCrypto.unb64(secret, length: secretBytes)) }
    }
}

/// The plan's data, as group sync sees it: on iOS, SwiftData and the saved
/// profile (see `SwiftDataPlan`); in tests, anything.
@MainActor
protocol PlanData: AnyObject {
    /// This device's id (16 bytes, base64url), which it stamps its own changes with.
    func deviceID() -> String

    /// Changes made on this phone after change number `afterSeq`, and the
    /// current wedding date.
    func localChanges(afterSeq: Int64) -> LocalChanges

    /// The whole plan, for a snapshot.
    func snapshot() -> LocalChanges

    /// Saves the changes that are newer than this phone's version of each
    /// item ("the most recent change is kept", SRS R11.4e).
    ///
    /// - Returns: how many items changed.
    func apply(_ changes: [ItemChange], weddingDate: WeddingDateValue?) -> Int

    /// The name of the person using this phone.
    func myName() -> String

    /// Another partner's own name, which replaces the one typed on this phone (SRS R11.5a).
    func setPartnerName(_ name: String)

    /// The member's own name from the team, for a phone that has none yet.
    func fillMyName(_ name: String)
}

/// Changes to send. `upToSeq` is the newest change number included.
nonisolated struct LocalChanges: Sendable {
    var changes: [ItemChange]
    var weddingDate: WeddingDateValue?
    var upToSeq: Int64
}
