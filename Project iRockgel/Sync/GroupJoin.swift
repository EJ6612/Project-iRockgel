//
//  GroupJoin.swift
//  Project iRockgel
//

import Foundation

/// Joining a server-first group from an invite link, on the joining device
/// (docs/sync-protocol.md, "Joining"; SRS R11.2).
///
/// 1. `start`: makes sure the member's inbox exists and sends the encrypted
///    join request. Both phones then show the same code (SRS R11.2d).
/// 2. `poll`, until the inviter approves or declines.
/// 3. Once the app has saved the new group, `confirm`, which deletes the invite.
///
/// Each step can be repeated with the same bytes if a connection drops.
nonisolated enum GroupJoin {
    /// Where a join is up to.
    nonisolated enum Progress: Sendable {
        /// The inviter hasn't answered yet.
        case waiting
        /// Approved: save the state, then call `confirm`.
        case approved(GroupState)
        /// Declined, cancelled, expired, or used by someone else.
        case gone
    }

    nonisolated enum JoinError: Error {
        case notServerInvite
        case accountOnOtherServer
        case needsAccount
    }

    /// Asks to join with `link` (a server-first group's invite) as `name`.
    ///
    /// - Parameters:
    ///   - account: the account to join with; required for a partner or
    ///     coordinator invite (SRS R12.1a). Nil for a viewer, who joins with
    ///     this device alone.
    ///   - deviceId: this device's id (16 bytes, base64url); a viewer's member id too.
    /// - Throws: `ServerError` 410 if the invite is gone.
    static func start(
        link: InviteLink, name: String, deviceId: String, account: AccountState?,
        now: Int64 = Int64(Date.now.timeIntervalSince1970 * 1000)
    ) async throws -> PendingJoin {
        guard let server = link.server else { throw JoinError.notServerInvite }
        if let account, account.server != server { throw JoinError.accountOnOtherServer }
        if account == nil && link.needsAccount { throw JoinError.needsAccount }
        let api = CloudAPI(server)
        let secret = link.secret

        // An account member: identity and inbox from the keyring, a new member
        // id for this team. A viewer: everything new, on this device only.
        let memberId: String
        let identity: Identity
        let deviceSecret: DeviceSecret
        let inboxSecret: InboxSecret
        let deviceSigningPrivate: String
        let deviceSigningPublic: String
        let device: MemberDevice
        if let account {
            memberId = GroupCrypto.b64(GroupCrypto.randomBytes(idBytes))
            identity = account.keyring.identity
            deviceSecret = try account.device
            inboxSecret = try account.keyring.inbox
            deviceSigningPrivate = account.deviceSigningPrivate
            deviceSigningPublic = account.deviceSigningPub
            device = try MemberDevice.certified(
                memberID: memberId, deviceID: account.deviceId, signingPub: account.deviceSigningPub,
                identityPrivateDER: try GroupCrypto.unb64(identity.signingPrivate), issued: now
            )
        } else {
            memberId = deviceId
            let signing = GroupCrypto.newKeyPair()
            let agreement = GroupCrypto.newKeyPair()
            identity = Identity(
                signingPrivate: GroupCrypto.b64(signing.privateDER),
                agreementPrivate: GroupCrypto.b64(agreement.privateDER),
                signingPub: GroupCrypto.b64(signing.publicDER),
                agreementPub: GroupCrypto.b64(agreement.publicDER)
            )
            deviceSecret = DeviceSecret.generate()
            inboxSecret = deviceSecret.viewerInboxSecret
            deviceSigningPrivate = identity.signingPrivate
            deviceSigningPublic = identity.signingPub
            device = MemberDevice(id: memberId, signingPub: identity.signingPub)
        }

        let inboxReader = try await GroupClient.openInbox(api: api, key: deviceSecret.deviceKey, inbox: inboxSecret, epoch: 1)
        let request = JoinRequest(
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(GroupClient.maxNameCharacters)),
            memberId: memberId,
            identitySigningPub: identity.signingPub,
            identityAgreementPub: identity.agreementPub,
            accountId: account?.accountId,
            deviceKeyHash: account == nil ? GroupCrypto.b64(deviceSecret.deviceKeyHash) : nil,
            device: account != nil ? device : nil,
            inboxId: GroupCrypto.b64(inboxSecret.inboxID),
            inboxSendKey: GroupCrypto.b64(inboxSecret.sendKey(epoch: 1))
        )
        let bytes = try GroupCrypto.encrypt(key: secret.key, plaintext: try GroupJSON.encode(request))
        let pending = PendingJoin(
            server: server,
            secret: GroupCrypto.b64(secret.bytes),
            role: link.role,
            name: request.name,
            myId: memberId,
            deviceId: account?.deviceId ?? memberId,
            signingPrivate: identity.signingPrivate,
            signingPublic: identity.signingPub,
            agreementPrivate: identity.agreementPrivate,
            agreementPublic: identity.agreementPub,
            deviceSigningPrivate: deviceSigningPrivate,
            deviceSigningPublic: deviceSigningPublic,
            accountId: account?.accountId,
            deviceSecret: GroupCrypto.b64(deviceSecret.bytes),
            inboxSecret: GroupCrypto.b64(inboxSecret.bytes),
            inboxReader: GroupCrypto.b64(inboxReader),
            request: GroupCrypto.b64(bytes),
            code: secret.code(request: bytes)
        )
        do {
            try await api.requestInvite(token: secret.token, request: bytes)
        } catch let error as ServerError {
            await abandon(pending)
            throw error
        }
        return pending
    }

    /// Sends the same join request again, e.g. after a dropped connection.
    static func resend(_ pending: PendingJoin) async throws {
        try await CloudAPI(pending.server).requestInvite(
            token: try pending.inviteSecret.token, request: try GroupCrypto.unb64(pending.request)
        )
    }

    /// Checks for the inviter's answer.
    static func poll(_ pending: PendingJoin) async throws -> Progress {
        let api = CloudAPI(pending.server)
        let answer: CloudAPI.InviteAnswer
        do {
            answer = try await api.inviteResponse(token: try pending.inviteSecret.token)
        } catch let error as ServerError where error.isGone {
            return .gone
        }
        switch answer {
        case .waiting: return .waiting
        case .approved(let welcome): return .approved(try openWelcome(pending, sealed: welcome))
        }
    }

    /// The welcome is saved: deletes the invite (SRS R11.9c). A repeat that finds it gone is fine.
    static func confirm(_ pending: PendingJoin) async throws {
        do {
            try await CloudAPI(pending.server).confirmResponse(token: try pending.inviteSecret.token)
        } catch let error as ServerError where error.isGone {
            // Already used.
        }
    }

    /// Joining didn't happen: a viewer's inbox is deleted from the server,
    /// and with it the viewer's device key. An account keeps its inbox.
    static func abandon(_ pending: PendingJoin) async {
        guard pending.accountId == nil,
              let device = try? DeviceSecret(GroupCrypto.unb64(pending.deviceSecret, length: secretBytes)),
              let inbox = try? InboxSecret(GroupCrypto.unb64(pending.inboxSecret, length: secretBytes))
        else { return }
        try? await CloudAPI(pending.server).deleteMailbox(key: device.deviceKey, mailbox: inbox.inboxID)
    }

    private static func openWelcome(_ pending: PendingJoin, sealed: Data) throws -> GroupState {
        let opened = try GroupCrypto.open(
            privateDER: try GroupCrypto.unb64(pending.agreementPrivate),
            publicDER: try GroupCrypto.unb64(pending.agreementPublic),
            sealed: sealed
        )
        let welcome = try GroupJSON.decode(Welcome.self, from: opened)
        guard welcome.group.method == .serverFirst else { throw GroupProtocolError.invalid("Not a server-first group") }
        guard welcome.roster.contains(where: { $0.id == pending.myId }) else { throw GroupProtocolError.invalid("Not in the roster") }
        if welcome.role != .vendor && welcome.secret == nil { throw GroupProtocolError.invalid("No group secret") }
        // Partners, the coordinator and vendors have accounts (SRS R12.1a).
        if welcome.role != .viewer && pending.accountId == nil { throw GroupProtocolError.invalid("No account") }
        var group = welcome.group
        // The group's server is the one this device joined through (SRS R11.11d).
        group.server = pending.server
        return GroupState(
            group: group,
            myId: pending.myId,
            deviceId: pending.deviceId,
            role: welcome.role,
            signingPrivate: pending.signingPrivate,
            signingPublic: pending.signingPublic,
            agreementPrivate: pending.agreementPrivate,
            agreementPublic: pending.agreementPublic,
            deviceSigningPrivate: pending.deviceSigningPrivate,
            deviceSigningPublic: pending.deviceSigningPublic,
            accountId: pending.accountId,
            deviceSecret: pending.deviceSecret,
            inboxSecret: pending.inboxSecret,
            groupSecret: welcome.secret,
            epoch: welcome.epoch,
            roster: welcome.roster,
            groupReader: welcome.reader,
            inboxReader: pending.inboxReader,
            // The plan comes from the team cloud (SRS R11.7c).
            more: GroupState.More(cloudToLoad: true)
        )
    }
}
