//
//  GroupJoin.swift
//  Project iRockgel
//

import Foundation

/// Joining a server-first team from an invite link, on the joining phone
/// (docs/sync-protocol.md, "Joining"; SRS R11.2):
///
/// 1. `start`: makes sure the member's inbox exists and sends the encrypted
///    join request. Both phones then show the same code (SRS R11.2d).
/// 2. `poll`, until the inviter approves or declines.
/// 3. Once the app has saved the new team, `confirm`, which deletes the invite.
///
/// Each step can be repeated with the same bytes if a connection drops.
enum GroupJoin {
    enum Progress {
        case waiting
        /// Approved: save the state, then call `confirm`.
        case approved(GroupState)
        /// Declined, cancelled, expired, or used by someone else.
        case gone
    }

    enum Problem: Error {
        case needsAccount
        case otherServer
        case notServerInvite
    }

    /// Asks to join with `link` as `name`.
    ///
    /// - Parameters:
    ///   - account: required for a partner or coordinator invite (SRS
    ///     R12.1a); nil for a viewer, who joins with this phone alone.
    ///   - deviceID: this phone's id; a viewer's member id too.
    /// - Throws: `AccountAPI.ServerError` 410 if the invite is gone.
    static func start(link: InviteLink, name: String, deviceID: String, account: AccountState?,
                      now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async throws -> PendingJoin {
        guard let server = link.server else { throw Problem.notServerInvite }
        if let account, account.server != server { throw Problem.otherServer }
        if account == nil && link.needsAccount { throw Problem.needsAccount }
        let api = GroupAPI(server: server)
        let secret = link.secret

        // An account member: identity and inbox from the keyring, a new member
        // id for this team. A viewer: everything new, on this phone only.
        let memberID: String
        let signingPrivate: Data, signingPublic: Data, agreementPrivate: Data, agreementPublic: Data
        let deviceSecret: DeviceSecret
        let inbox: InboxSecret
        let deviceSigningPrivate: Data, deviceSigningPublic: Data
        var device: MemberDevice?
        if let account {
            guard let identity = account.keyring.identity, let inboxBytes = account.keyring.inboxSecret else {
                throw GroupCrypto.ProtocolError.malformed
            }
            memberID = GroupKeys.newID()
            (signingPrivate, signingPublic) = (identity.signingPrivate, identity.signingPublic)
            (agreementPrivate, agreementPublic) = (identity.agreementPrivate, identity.agreementPublic)
            deviceSecret = DeviceSecret(bytes: account.deviceSecret)
            inbox = InboxSecret(bytes: inboxBytes)
            (deviceSigningPrivate, deviceSigningPublic) = (account.deviceSigningPrivate, account.deviceSigningPublic)
            device = try MemberDevice.certified(memberID: memberID, deviceID: account.deviceID,
                                                signingPub: GroupCrypto.b64(account.deviceSigningPublic),
                                                identityKey: identity.signingPrivate, issued: now)
        } else {
            memberID = deviceID
            (signingPrivate, signingPublic) = GroupCrypto.newSigningKey()
            (agreementPrivate, agreementPublic) = GroupCrypto.newAgreementKey()
            deviceSecret = DeviceSecret(bytes: GroupKeys.newSecret())
            inbox = deviceSecret.viewerInboxSecret
            (deviceSigningPrivate, deviceSigningPublic) = (signingPrivate, signingPublic)
        }

        let inboxReader = try await GroupClient.openInbox(api, key: deviceSecret.deviceKey, inbox: inbox, epoch: 1)
        let request = JoinRequest(
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(GroupClient.maxNameCharacters)),
            memberId: memberID,
            identitySigningPub: GroupCrypto.b64(signingPublic),
            identityAgreementPub: GroupCrypto.b64(agreementPublic),
            accountId: account?.accountID,
            deviceKeyHash: account == nil ? GroupCrypto.b64(deviceSecret.deviceKeyHash) : nil,
            device: device,
            inboxId: GroupCrypto.b64(inbox.inboxID),
            inboxSendKey: GroupCrypto.b64(inbox.sendKey(epoch: 1))
        )
        let bytes = try GroupCrypto.encrypt(key: secret.key, GroupJSON.encode(request))
        let pending = PendingJoin(
            server: server, secret: GroupCrypto.b64(secret.bytes), role: link.role, name: request.name,
            myId: memberID, deviceId: account?.deviceID ?? memberID,
            signingPrivate: GroupCrypto.b64(signingPrivate), signingPublic: GroupCrypto.b64(signingPublic),
            agreementPrivate: GroupCrypto.b64(agreementPrivate), agreementPublic: GroupCrypto.b64(agreementPublic),
            deviceSigningPrivate: GroupCrypto.b64(deviceSigningPrivate),
            deviceSigningPublic: GroupCrypto.b64(deviceSigningPublic),
            accountId: account?.accountID, deviceSecret: GroupCrypto.b64(deviceSecret.bytes),
            inboxSecret: GroupCrypto.b64(inbox.bytes), inboxReader: GroupCrypto.b64(inboxReader),
            request: GroupCrypto.b64(bytes), code: secret.code(bytes)
        )
        do {
            try await api.requestInvite(token: secret.token, request: bytes)
        } catch {
            await abandon(pending)
            throw error
        }
        return pending
    }

    /// Sends the same join request again, e.g. after a dropped connection.
    static func resend(_ pending: PendingJoin) async throws {
        try await GroupAPI(server: pending.server).requestInvite(token: pending.inviteSecret.token,
                                                                 request: try GroupCrypto.unb64(pending.request))
    }

    /// Checks for the inviter's answer.
    static func poll(_ pending: PendingJoin) async throws -> Progress {
        let answer: GroupAPI.InviteAnswer
        do {
            answer = try await GroupAPI(server: pending.server).inviteResponse(token: pending.inviteSecret.token)
        } catch let error as GroupAPI.ServerError where error.status == 410 {
            return .gone
        }
        switch answer {
        case .waiting: return .waiting
        case .approved(let sealed): return .approved(try openWelcome(pending, sealed))
        }
    }

    /// The welcome is saved: deletes the invite (SRS R11.9c). A repeat that finds it gone is fine.
    static func confirm(_ pending: PendingJoin) async throws {
        do {
            try await GroupAPI(server: pending.server).confirmResponse(token: pending.inviteSecret.token)
        } catch let error as GroupAPI.ServerError where error.status == 410 {}
    }

    /// Joining didn't happen: a viewer's inbox is deleted from the server,
    /// and with it the viewer's device key. An account keeps its inbox.
    static func abandon(_ pending: PendingJoin) async {
        guard pending.accountId == nil,
              let deviceBytes = try? GroupCrypto.unb64(pending.deviceSecret),
              let inbox = try? GroupCrypto.unb64(pending.inboxSecret)
        else { return }
        let device = DeviceSecret(bytes: deviceBytes)
        try? await GroupAPI(server: pending.server).deleteMailbox(key: device.deviceKey,
                                                                  InboxSecret(bytes: inbox).inboxID)
    }

    private static func openWelcome(_ pending: PendingJoin, _ sealed: Data) throws -> GroupState {
        let welcome = try GroupJSON.decode(
            GroupCrypto.open(privateKey: try GroupCrypto.unb64(pending.agreementPrivate),
                             publicKey: try GroupCrypto.unb64(pending.agreementPublic), sealed),
            as: Welcome.self)
        guard welcome.group.method == .server, welcome.roster.contains(where: { $0.id == pending.myId }),
              welcome.role == .vendor || welcome.secret != nil,
              // Partners, the coordinator and vendors have accounts (SRS R12.1a).
              welcome.role == .viewer || pending.accountId != nil
        else { throw GroupCrypto.ProtocolError.malformed }
        var group = welcome.group
        // The team's server is the one this phone joined through (SRS R11.11d).
        group.server = pending.server
        var state = GroupState(
            group: group, myId: pending.myId, deviceId: pending.deviceId, role: welcome.role,
            signingPrivate: pending.signingPrivate, signingPublic: pending.signingPublic,
            agreementPrivate: pending.agreementPrivate, agreementPublic: pending.agreementPublic,
            deviceSigningPrivate: pending.deviceSigningPrivate, deviceSigningPublic: pending.deviceSigningPublic,
            accountId: pending.accountId, deviceSecret: pending.deviceSecret, inboxSecret: pending.inboxSecret,
            groupSecret: welcome.secret
        )
        state.epoch = welcome.epoch
        state.roster = welcome.roster
        state.groupReader = welcome.reader
        state.inboxReader = pending.inboxReader
        // The plan comes from the team cloud.
        state.cloudToLoad = true
        return state
    }
}
