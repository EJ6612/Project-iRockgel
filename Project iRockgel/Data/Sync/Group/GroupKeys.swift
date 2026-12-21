//
//  GroupKeys.swift
//  Project iRockgel
//

import Foundation

/// The values each phone derives from its secrets (docs/sync-protocol.md,
/// "Keys"). A shared secret only sets a mailbox's address and encrypts what
/// is in it; access to the server is always a device key or an account's grant.
nonisolated enum GroupKeys {
    static let secretBytes = 32
    /// Member ids, device ids and reader ids.
    static let idBytes = 16

    static func newSecret() -> Data { GroupCrypto.randomBytes(secretBytes) }
    static func newID() -> String { GroupCrypto.b64(GroupCrypto.randomBytes(idBytes)) }
}

/// The group secret `G` for one epoch. Held by partners, the coordinator and
/// viewers, never vendors (SRS R11.6b).
nonisolated struct GroupSecret: Sendable {
    let bytes: Data
    var mailboxID: Data { GroupCrypto.derive(bytes, "rockgel/group/mailbox") }
    var encryptKey: Data { GroupCrypto.derive(bytes, "rockgel/group/encrypt") }
    /// Encrypts the team cloud (SRS R11.7).
    var cloudKey: Data { GroupCrypto.derive(bytes, "rockgel/group/cloud") }
    /// The key of the team's Wi-Fi tag and connections (SRS R13).
    var wifiKey: Data { GroupCrypto.derive(bytes, "rockgel/wifi/group") }
}

/// A vendor account's secret `V` (SRS R11.6c).
nonisolated struct VendorSecret: Sendable {
    let bytes: Data
    var mailboxID: Data { GroupCrypto.derive(bytes, "rockgel/vendor/mailbox") }
    var encryptKey: Data { GroupCrypto.derive(bytes, "rockgel/vendor/encrypt") }
}

/// A device's own secret `P`, which never leaves it.
nonisolated struct DeviceSecret: Sendable {
    let bytes: Data
    /// This device's access to the server.
    var deviceKey: Data { Accounts.deviceKey(bytes) }
    var deviceKeyHash: Data { GroupCrypto.sha256(deviceKey) }
    /// A viewer's inbox secret; an account's is in its keyring.
    var viewerInboxSecret: InboxSecret { InboxSecret(bytes: GroupCrypto.derive(bytes, "rockgel/inbox/secret")) }
}

/// A member's inbox secret `I`: their personal inbox.
nonisolated struct InboxSecret: Sendable {
    let bytes: Data
    var inboxID: Data { GroupCrypto.derive(bytes, "rockgel/inbox/mailbox") }
    /// Lets the team send to the inbox during `epoch`.
    func sendKey(epoch: Int) -> Data { GroupCrypto.derive(bytes, "rockgel/inbox/send/\(epoch)") }
}

/// An invite's one-time secret `S` (SRS R11.6d).
nonisolated struct InviteSecret: Sendable, Equatable {
    let bytes: Data
    /// `T`: the server knows the invite only by SHA-256 of this.
    var token: Data { GroupCrypto.derive(bytes, "rockgel/invite/token") }
    /// `Kinv`: encrypts the join request.
    var key: Data { GroupCrypto.derive(bytes, "rockgel/invite/key") }
    /// Names the invite in `invite` messages; gives no way to join.
    var id: Data { GroupCrypto.derive(bytes, "rockgel/invite/id") }
    /// The Wi-Fi join tag's key (Wi-Fi-only teams).
    var wifiKey: Data { GroupCrypto.derive(bytes, "rockgel/wifi/join") }

    /// The 6-digit code both phones show for the exact join request bytes:
    /// the first 4 bytes of an HMAC, big-endian, mod 1,000,000 (SRS R11.2d).
    func code(_ request: Data) -> String {
        let mac = [UInt8](GroupCrypto.hmac(key: GroupCrypto.derive(bytes, "rockgel/invite/code"), data: request))
        let number = UInt32(mac[0]) << 24 | UInt32(mac[1]) << 16 | UInt32(mac[2]) << 8 | UInt32(mac[3])
        return String(format: "%06u", number % 1_000_000)
    }

    static func generate() -> InviteSecret { InviteSecret(bytes: GroupKeys.newSecret()) }
}
