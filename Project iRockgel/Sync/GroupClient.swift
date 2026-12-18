//
//  GroupClient.swift
//  Project iRockgel
//

import Foundation

/// One device's side of a server-first sync group (SRS R11, R12): inviting
/// and approving members, online sync, the member's other devices, and
/// removing members. Follows docs/sync-protocol.md, version 2.
///
/// One call runs at a time. Every change to `state` is saved through `save`
/// before the next server call, so a call interrupted at any point can be
/// repeated.
@MainActor
final class GroupClient {
    nonisolated static let maxPartners = 2
    nonisolated static let maxNameCharacters = 100
    nonisolated static let inviteLifetimeMillis: Int64 = 72 * 3_600_000
    /// After a new group secret, a member sends its changes from this long ago again.
    nonisolated static let resendMillis: Int64 = 30 * 24 * 3_600_000
    /// The most payload bytes in one message; a server message is at most
    /// 4 MiB, and base64 adds a third.
    nonisolated static let maxPartBytes = 2_000_000

    nonisolated static let dayMillis: Int64 = 24 * 3_600_000
    /// Tries to update the team cloud when it keeps changing meanwhile.
    nonisolated static let cloudAttempts = 3
    /// The server keeps a team cloud's 3 newest daily backups (cloudBackupsKept).
    nonisolated static let cloudBackupsKept = 3
    nonisolated static let wifiHelloLabel = Data("rockgel/wifi/hello/v1".utf8)
    /// `handle`'s answer for a message that is only accepted from the group mailbox.
    private nonisolated static let notOverWifi = -1

    private(set) var state: GroupState
    private let save: (GroupState) -> Void
    private let now: () -> Int64
    private let lock = AsyncLock()
    /// The group envelopes of the last 30 days and the outbox ("The log").
    let log: EnvelopeLog

    /// - Parameter save: stores the state; on iOS, in the Keychain.
    init(
        _ initial: GroupState, save: @escaping (GroupState) -> Void, now: @escaping () -> Int64 = currentMillis,
        log: EnvelopeLog = EnvelopeLog()
    ) {
        state = initial
        self.save = save
        self.now = now
        self.log = log
    }

    private var api: CloudAPI {
        get throws {
            guard let server = state.group.server else { throw GroupClientError.missing("server") }
            return CloudAPI(server)
        }
    }

    /// This device's server access.
    private var key: Data {
        get throws {
            guard let device = state.device else { throw GroupClientError.missing("device secret") }
            return device.deviceKey
        }
    }

    private var inbox: InboxSecret {
        get throws {
            guard let inbox = state.inbox else { throw GroupClientError.missing("inbox secret") }
            return inbox
        }
    }

    private var groupSecret: GroupSecret {
        get throws {
            guard let secret = state.secret else { throw GroupClientError.missing("group secret") }
            return secret
        }
    }

    private func update(_ next: GroupState) {
        save(next)
        state = next
    }

    private func mutate(_ body: (inout GroupState) -> Void) {
        var next = state
        body(&next)
        update(next)
    }

    private func updateMember(_ id: String, _ body: (inout Member) -> Void) {
        var next = state
        guard let index = next.roster.firstIndex(where: { $0.id == id }) else { return }
        body(&next.roster[index])
        update(next)
    }

    /// Changes the state outside the protocol, e.g. noting that the team is in the keyring.
    func edit(_ body: (inout GroupState) -> Void) async {
        await lock.run { mutate(body) }
    }

    // MARK: Inviting (SRS R11.2)

    /// Opens an invite for `role` and returns its link (SRS R11.2b).
    ///
    /// - Throws: `InviteNotAllowed` if this member may not invite that role,
    ///   or the role is full, counting open invites (SRS R11.1b, R11.1c).
    func createInvite(role: Role, vendorId: String? = nil) async throws -> InviteLink {
        try await lock.run { () async throws -> InviteLink in
            let s = state
            guard s.group.method == .serverFirst else { throw GroupClientError.missing("server") }
            try checkMayInvite(s, role: role)
            if roleIsFull(s, role: role, vendorId: vendorId) { throw InviteNotAllowed(reason: .roleFull) }

            let secret = InviteSecret.generate()
            let expires = try await api.createInvite(key: try key, token: secret.token)
            let expiresAt = Self.parseTime(expires) ?? (now() + Self.inviteLifetimeMillis)
            let mine = MyInvite(secret: GroupCrypto.b64(secret.bytes), role: role, expiresAt: expiresAt, vendorId: vendorId)
            let open = OpenInvite(id: mine.id, role: role, vendorId: vendorId, expiresAt: expiresAt)
            do {
                try await sendToGroup(.invite(InvitePayload(
                    state: InvitePayload.open, id: open.id, role: role, vendorId: vendorId, expiresAt: expiresAt
                )))
            } catch {
                try? await api.cancelInvite(key: try key, token: secret.token)
                throw error
            }
            mutate { state in
                state.myInvites.append(mine)
                state.invites.append(open)
            }
            return InviteLink(server: s.group.server, role: role, secret: secret)
        }
    }

    /// Where one of this phone's invites is up to.
    enum InviteProgress: Equatable {
        /// Nobody has asked to join yet.
        case waiting
        /// Someone asked: show their name, the role and the code (SRS R11.2d).
        case requested(name: String, code: String)
        /// Approved; the joiner hasn't collected it yet.
        case approved
        /// Used, declined, cancelled or expired.
        case gone
    }

    /// Checks one of this phone's invites for a join request.
    func checkInvite(_ inviteId: String) async throws -> InviteProgress {
        try await lock.run { () async throws -> InviteProgress in
            guard let mine = state.myInvites.first(where: { $0.id == inviteId }) else { return .gone }
            // Approved; the rest of approving is finished at the next sync.
            if mine.member != nil { return .approved }
            let status: CloudAPI.InviteStatus
            do {
                status = try await api.inviteStatus(key: try key, token: try mine.inviteSecret.token)
            } catch let error as ServerError where error.isGone {
                await closeInvite(mine)
                return .gone
            }
            switch status.state {
            case "requested":
                guard let request = status.joinRequest else { return .waiting }
                let joinRequest = try readJoinRequest(mine, request: request)
                return .requested(name: joinRequest.name, code: try mine.inviteSecret.code(request: request))
            case "approved":
                return .approved
            default:
                return .waiting
            }
        }
    }

    /// Approves the join request on an invite, after the inviter compared
    /// the code (SRS R11.2d). Gives the joiner's account (or a viewer's
    /// device key) its access, sends the sealed welcome, tells the group,
    /// and updates the team cloud, from which the joiner loads the plan.
    ///
    /// Safe to repeat if it fails partway: every step is.
    ///
    /// - Returns: the new member.
    /// - Throws: `InviteNotAllowed` if the role filled up meanwhile; the request is then declined.
    @discardableResult
    func approveInvite(_ inviteId: String, plan: PlanData) async throws -> Member {
        try await lock.run { () async throws -> Member in
            guard var mine = state.myInvites.first(where: { $0.id == inviteId }) else { throw ServerError(status: 410) }
            if let member = mine.member {
                try await finishApproval(mine, plan: plan)
                return member
            }
            let token = try mine.inviteSecret.token
            let status = try await api.inviteStatus(key: try key, token: token)
            guard let request = status.joinRequest else { throw GroupClientError.nobodyAsked }
            let joinRequest = try readJoinRequest(mine, request: request)

            if mine.welcome == nil && roleIsFull(state, role: mine.role, vendorId: mine.vendorId, exceptInvite: mine.id) {
                try? await api.declineInvite(key: try key, token: token)
                await closeInvite(mine)
                throw InviteNotAllowed(reason: .roleFull)
            }

            let member = try memberFromRequest(joinRequest, mine: mine)
            guard member.devices.count == 1, let device = member.devices.first else {
                throw GroupProtocolError.invalid("One device expected")
            }
            let mailbox = try groupSecret.mailboxID
            switch mine.role {
            case .partner, .coordinator:
                guard let accountId = member.accountId, let role = Self.groupRole(mine.role) else {
                    throw GroupProtocolError.invalid("No account")
                }
                try await api.grantAccount(key: try key, mailbox: mailbox, accountID: accountId, role: role)
            case .viewer:
                let hash = try GroupCrypto.unb64(member.deviceKeyHash ?? "", length: 32)
                try await api.grantKey(key: try key, mailbox: mailbox, keyHash: hash, role: "reader")
            case .vendor:
                throw InviteNotAllowed(reason: .notYetSupported)
            }

            // A reader id for the joiner's device, registered now so it gets every
            // message sent from here on, even before it first syncs.
            let reader: Data
            if let saved = mine.reader {
                reader = try GroupCrypto.unb64(saved, length: idBytes)
            } else {
                reader = GroupCrypto.randomBytes(idBytes)
            }
            try await registerReader(mailbox: mailbox, reader: reader, member: member, deviceId: device.id)

            let roster = state.roster.filter { $0.id != member.id } + [member]
            let welcome: Data
            if let saved = mine.welcome {
                welcome = try GroupCrypto.unb64(saved)
            } else {
                let contents = Welcome(
                    role: mine.role,
                    group: state.group,
                    server: state.group.server,
                    secret: state.groupSecret,
                    epoch: state.epoch,
                    roster: roster,
                    reader: GroupCrypto.b64(reader)
                )
                welcome = try GroupCrypto.seal(
                    recipientPublicDER: try GroupCrypto.unb64(member.agreementPub),
                    plaintext: try GroupJSON.encode(contents)
                )
            }
            mine.reader = GroupCrypto.b64(reader)
            mine.welcome = GroupCrypto.b64(welcome)
            replaceInvite(mine)

            try await api.approveInvite(key: try key, token: token, welcome: welcome)
            mine.member = member
            replaceInvite(mine)
            mutate { $0.roster = roster }
            try await finishApproval(mine, plan: plan)
            return member
        }
    }

    /// The roster entry a join request describes. Partners and the
    /// coordinator must come with an account and a device its identity key
    /// vouches for (SRS R12.1a); a viewer with its device key's hash.
    private func memberFromRequest(_ request: JoinRequest, mine: MyInvite) throws -> Member {
        guard (try? GroupCrypto.unb64(request.memberId, length: idBytes)) != nil else {
            throw GroupProtocolError.invalid("Bad member id")
        }
        var member = Member(
            id: request.memberId,
            role: mine.role,
            name: String(request.name.prefix(Self.maxNameCharacters)),
            signingPub: request.identitySigningPub,
            agreementPub: request.identityAgreementPub,
            inboxId: request.inboxId,
            inboxSendKey: request.inboxSendKey,
            vendorId: mine.vendorId
        )
        if mine.role == .viewer {
            guard let hash = request.deviceKeyHash, (try? GroupCrypto.unb64(hash, length: 32)) != nil else {
                throw GroupProtocolError.invalid("The join request has no device key")
            }
            member.deviceKeyHash = hash
            member.devices = [MemberDevice(id: request.memberId, signingPub: request.identitySigningPub)]
        } else {
            guard let accountId = request.accountId else { throw GroupProtocolError.invalid("The join request has no account") }
            guard let device = request.device else { throw GroupProtocolError.invalid("The join request has no device") }
            member.accountId = accountId
            member.devices = [device]
            guard device.cert != nil, device.isValid(for: member) else { throw GroupProtocolError.invalid("Bad device certificate") }
        }
        return member
    }

    /// Declines the join request on an invite, which ends it (SRS R11.2d).
    func declineInvite(_ inviteId: String) async throws {
        try await lock.run { () async throws -> Void in
            guard let mine = state.myInvites.first(where: { $0.id == inviteId }) else { return }
            do {
                try await api.declineInvite(key: try key, token: try mine.inviteSecret.token)
            } catch let error as ServerError where error.isGone {
                // Already gone.
            }
            await closeInvite(mine)
        }
    }

    /// Cancels one of this phone's invites (SRS R11.2b).
    func cancelInvite(_ inviteId: String) async throws {
        try await lock.run { () async throws -> Void in
            guard let mine = state.myInvites.first(where: { $0.id == inviteId }) else { return }
            do {
                try await api.cancelInvite(key: try key, token: try mine.inviteSecret.token)
            } catch let error as ServerError where error.isGone {
                // Already gone.
            }
            await closeInvite(mine)
        }
    }

    // MARK: Syncing (SRS R11.4)

    /// What one sync did: how many items changed on this phone, and how many were sent.
    struct SyncResult: Equatable {
        var applied: Int
        var sent: Int
    }

    /// One online sync ("A sync"): sends this device's changes, then
    /// fetches, checks and applies everyone else's, from the inbox and the
    /// group mailbox, acknowledging as it goes. On a partner's device it
    /// then checks the server's member list for signed-out devices and
    /// deleted accounts.
    ///
    /// - Throws: `DeviceSignedOut` if this device's account key no longer works.
    @discardableResult
    func sync(plan: PlanData) async throws -> SyncResult {
        try await lock.run { try await syncLocked(plan) }
    }

    private func syncLocked(_ plan: PlanData, retried: Bool = false) async throws -> SyncResult {
        if state.removed { return SyncResult(applied: 0, sent: 0) }
        var applied = 0
        var sent = 0
        do {
            // A removal this phone started and didn't finish.
            if let removal = state.removal { try await continueRemoval(removal, plan: plan) }
            // A device new to the team says so first ("Signing in on a new device").
            if !state.deviceAnnounced { try await announceDevice() }
            // The inbox first: it may hold a new group secret ("Removing a member").
            applied += try await fetchInbox(plan)
            // The plan from the team cloud, after joining, signing in or a new epoch (SRS R11.7c).
            if state.cloudToLoad { applied += try await loadCloud(plan) }
            if state.rekeyFollowUp { try await followUpRekey() }
            // Approvals a dropped connection interrupted.
            for mine in state.myInvites where mine.member != nil {
                try await finishApproval(mine, plan: plan)
            }
            await dropExpiredInvites()
            if state.role.canEdit {
                // 1. The outbox: this phone's changes, and any it made for Wi-Fi sync.
                sent = try queueOwnChanges(plan)
                if try await sendWaiting(mineOnly: true) > 0 { markCloudPending() }
                try await shareOwnName(plan)
            }
            // 2–4. Until the roster arrives (from the team cloud), nothing on the group mailbox can be checked.
            if !state.roster.isEmpty { applied += try await fetchGroup(plan) }
            // A cloud signed by a member this device has only just heard of, or a restore.
            if state.cloudToLoad && !state.roster.isEmpty { applied += try await loadCloud(plan) }
            // 5. What this phone received over Wi-Fi and the mailbox doesn't have yet (SRS R13.4c).
            if state.role.canEdit, try await sendWaiting(mineOnly: false) > 0 { markCloudPending() }
            // A new phone takes the member's own name from the roster.
            if let name = state.member(state.myId)?.name { plan.fillMyName(name) }
            // 7.
            if state.role == .partner && !state.roster.isEmpty {
                try await checkServerMembers(plan)
                try await removeLeavers(plan)
                if now() - state.earlierCheckedAt >= Self.dayMillis { try await checkEarlierSecrets() }
            }
            // 8. The team cloud, if this phone sent changes, or there is none yet.
            if state.role.canEdit && !state.roster.isEmpty && (state.cloudPending || state.cloudVersion == 0) {
                _ = try await updateCloud(plan)
            }
            log.prune(epoch: state.epoch, since: now() - EnvelopeLog.keepMillis)
        } catch let gone as GroupMailboxGone {
            // The group mailbox is gone or shut to this device: either the
            // group moved to a new secret, whose rekey is now in the inbox
            // (sent before the old mailbox was deleted), or this member was
            // removed, or the team's data was deleted (SRS R12.7e).
            let epoch = state.epoch
            do {
                applied += try await fetchInbox(plan)
            } catch let error as ServerError where error.isUnauthorized {
                return try signedOutOrRemoved()
            }
            if state.epoch != epoch && !retried { return try await syncLocked(plan, retried: true) }
            end(gone.status == 404 ? .gone : .removed)
            return SyncResult(applied: applied, sent: sent)
        } catch let error as ServerError where error.isUnauthorized {
            return try signedOutOrRemoved()
        }
        mutate { $0.lastSyncAt = now() }
        return SyncResult(applied: applied, sent: sent)
    }

    // 401: the server no longer knows this device's key. An account's device
    // was signed out; a viewer's key went with its last mailbox.
    private func signedOutOrRemoved() throws -> SyncResult {
        if state.accountId != nil {
            end(.signedOut)
            throw DeviceSignedOut()
        }
        end(.removed)
        return SyncResult(applied: 0, sent: 0)
    }

    private func end(_ reason: EndReason) {
        mutate {
            $0.removed = true
            $0.endReason = reason
        }
    }

    /// Tells the team about this device, which signed in to an account that
    /// is already in it: a certificate from the member's identity key, a
    /// `device-add` on the group mailbox, and readers on the group mailbox
    /// and the inbox. The plan and roster then come from the team cloud.
    private func announceDevice() async throws {
        let s = state
        let mailbox = try groupSecret.mailboxID
        let groupReader = try s.groupReader.map { try GroupCrypto.unb64($0, length: idBytes) } ?? GroupCrypto.randomBytes(idBytes)
        let inboxReader = try s.inboxReader.map { try GroupCrypto.unb64($0, length: idBytes) } ?? GroupCrypto.randomBytes(idBytes)
        // Saved before the server calls, so a repeat uses the same ids.
        mutate {
            $0.groupReader = GroupCrypto.b64(groupReader)
            $0.inboxReader = GroupCrypto.b64(inboxReader)
        }
        let groupAfter = try await groupCall { try await api.addReader(key: try key, mailbox: mailbox, reader: groupReader) }
        let inboxAfter = try await api.addReader(key: try key, mailbox: try inbox.inboxID, reader: inboxReader)
        let device = try MemberDevice.certified(
            memberID: s.myId, deviceID: s.deviceId, signingPub: s.deviceSigningPublic,
            identityPrivateDER: try GroupCrypto.unb64(s.signingPrivate), issued: now()
        )
        try await sendToGroup(.roster(try RosterPayload.addDevice(memberID: s.myId, device: device)))
        mutate {
            $0.deviceAnnounced = true
            $0.groupAfter = max($0.groupAfter, groupAfter)
            $0.inboxAfter = max($0.inboxAfter, inboxAfter)
        }
    }

    /// Puts this phone's changes not yet sent into the outbox (`log`), as
    /// envelopes: sent to the group mailbox at the next online sync, and
    /// over Wi-Fi meanwhile.
    ///
    /// - Returns: how many changes.
    private func queueOwnChanges(_ plan: PlanData) throws -> Int {
        let local = plan.localChanges(afterSeq: state.sentUpToSeq)
        let dateSent = state.weddingDateSent
        let date = local.weddingDate.flatMap { $0.stamp.wallMillis > dateSent ? $0 : nil }
        let parts = Self.chunk(local.changes)
        if parts.isEmpty, let date {
            try queueToGroup(.changes(ChangesPayload(changes: [], weddingDate: date)))
        }
        for (index, part) in parts.enumerated() {
            try queueToGroup(.changes(ChangesPayload(changes: part, weddingDate: index == 0 ? date : nil)))
        }
        mutate {
            $0.sentUpToSeq = max($0.sentUpToSeq, local.upToSeq)
            $0.weddingDateSent = max($0.weddingDateSent, date?.stamp.wallMillis ?? 0)
        }
        return local.changes.count
    }

    // The user changed their own name: tell the group (SRS R11.5a).
    private func shareOwnName(_ plan: PlanData) async throws {
        guard let me = state.me else { return }
        let name = String(plan.myName().trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameCharacters))
        if name.isEmpty || name == me.name { return }
        var updated = me
        updated.name = name
        try await sendToGroup(.roster(try RosterPayload.of(RosterPayload.update, updated)))
        updateMember(me.id) { $0 = updated }
    }

    private func fetchGroup(_ plan: PlanData) async throws -> Int {
        let secret = try groupSecret
        let epoch = state.epoch
        let reader = try state.groupReader.map { try GroupCrypto.unb64($0, length: idBytes) }
        var applied = 0
        var gapChecked = false
        while true {
            let after = state.groupAfter
            let page = try await groupCall { try await api.fetch(key: try key, mailbox: secret.mailboxID, after: after) }
            if !gapChecked, let first = page.messages.first, after > 0, first.seq > after + 1 {
                // Messages this device never fetched have expired (SRS R11.9b):
                // the team cloud has what they changed.
                gapChecked = true
                mutate { $0.cloudToLoad = true }
                applied += try await loadCloud(plan)
            }
            for message in page.messages {
                // One that came over Wi-Fi first was applied then ("The log").
                let logged = log.entry(EnvelopeLog.idOf(message.body))
                if logged?.received != true {
                    applied += max(0, try await handle(plan, body: message.body, viaInbox: false))
                }
                try log.add(message.body, epoch: epoch, at: now(), onMailbox: true)
                // A rekey can't arrive here, but stop if the epoch moved.
                if state.secret?.mailboxID != secret.mailboxID { return applied }
            }
            guard let last = page.messages.last?.seq else { break }
            if let reader {
                try await groupCall { try await api.ack(key: try key, mailbox: secret.mailboxID, reader: reader, upTo: last) }
            }
            mutate { $0.groupAfter = last }
            if !page.more { break }
        }
        return applied
    }

    /// Runs a call on the group mailbox, turning "gone" answers into `GroupMailboxGone`.
    @discardableResult
    private func groupCall<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as ServerError where error.isUnauthorized || error.status == 403 || error.status == 404 {
            throw GroupMailboxGone(status: error.status)
        }
    }

    private func fetchInbox(_ plan: PlanData) async throws -> Int {
        let inboxID = try inbox.inboxID
        let reader = try state.inboxReader.map { try GroupCrypto.unb64($0, length: idBytes) }
        var applied = 0
        while true {
            let page = try await api.fetch(key: try key, mailbox: inboxID, after: state.inboxAfter)
            for message in page.messages {
                applied += try await handle(plan, body: message.body, viaInbox: true)
            }
            guard let last = page.messages.last?.seq else { break }
            if let reader {
                try await api.ack(key: try key, mailbox: inboxID, reader: reader, upTo: last)
            }
            mutate { $0.inboxAfter = last }
            if !page.more { break }
        }
        return applied
    }

    /// Checks one message and applies it. A message that doesn't decrypt,
    /// isn't signed by one of a member's devices, is from another epoch, or
    /// that the sender's role may not send, is dropped (SRS R11.6e).
    ///
    /// - Returns: how many items it changed.
    private func handle(_ plan: PlanData, body: Data, viaInbox: Bool, viaWifi: Bool = false) async throws -> Int {
        let s = state
        let opened: OpenedEnvelope
        if viaInbox {
            let inboxID = try inbox.inboxID
            let agreementPrivate = try GroupCrypto.unb64(s.agreementPrivate)
            let agreementPublic = try GroupCrypto.unb64(s.agreementPublic)
            guard let envelope = try? Envelopes.openInbox(
                body, inboxID: inboxID, agreementPrivateDER: agreementPrivate, agreementPub: agreementPublic
            ) else { return 0 }
            opened = envelope
        } else {
            let secret = try groupSecret
            guard let envelope = try? Envelopes.openMailbox(body, mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey) else {
                return 0
            }
            opened = envelope
        }
        guard opened.epoch == s.epoch else { return 0 }
        guard let payload = try? GroupPayload.decode(opened.inner) else { return 0 }

        // A device that signed in and has no roster yet: its first snapshot.
        if s.roster.isEmpty {
            if viaInbox, case .snapshot(let snapshot) = payload,
               let applied = acceptFirstSnapshot(opened, snapshot, plan: plan) {
                return applied
            }
            return 0
        }

        guard let sender = s.member(opened.fromID) else { return 0 }
        // Only the server has checked that a new device is signed in to its account.
        if viaWifi, case .roster(let change) = payload, change.action == RosterPayload.deviceAdd { return Self.notOverWifi }
        let signingKey: Data
        if case .roster(let change) = payload, change.action == RosterPayload.deviceAdd {
            // Signed by the new device itself, which its certificate vouches for.
            guard !viaInbox, let device = change.addedDevice, change.memberID == sender.id,
                  device.id == opened.deviceID, device.cert != nil, device.isValid(for: sender),
                  let key = try? GroupCrypto.unb64(device.signingPub)
            else { return 0 }
            signingKey = key
        } else {
            guard let key = sender.deviceSigningKey(opened.deviceID) else { return 0 }
            signingKey = key
        }
        guard opened.isVerified(by: signingKey) else { return 0 }

        switch payload {
        case .changes(let changes):
            guard sender.role.canEdit, !viaInbox else { return 0 }
            // A device can only send its own changes.
            let own = changes.changes.filter { $0.stamp.deviceID == opened.deviceID }
            let date = changes.weddingDate.flatMap { $0.stamp.deviceID == opened.deviceID ? $0 : nil }
            if let date {
                mutate { $0.weddingDateSent = max($0.weddingDateSent, date.stamp.wallMillis) }
            }
            noteSeen(own)
            return plan.apply(own, weddingDate: date)
        case .snapshot(let snapshot):
            guard sender.role.canEdit else { return 0 }
            let known = Set(state.roster.map(\.id))
            let added = snapshot.roster.filter { !known.contains($0.id) }
            if !added.isEmpty { mutate { $0.roster += added } }
            return applySnapshotPlan(snapshot, plan: plan)
        case .roster(let change):
            if !viaInbox { try await applyRoster(sender: sender, senderDevice: opened.deviceID, change: change, plan: plan) }
            updatePartnerName(plan)
            return 0
        case .invite(let invite):
            if !viaInbox && sender.role.canEdit { applyInviteMessage(invite) }
            return 0
        case .syncExtend:
            // Sync ending after the wedding comes later, as on Android.
            return 0
        case .rekey(let rekey):
            if viaInbox { try await applyRekey(sender: sender, rekey: rekey, plan: plan) }
            return 0
        case .rekeyBundle(let bundle):
            // Kept for passing on over Wi-Fi to a member who missed their rekey (SRS R13.5c).
            if !viaInbox && sender.role == .partner && bundle.epoch == state.epoch {
                mutate { $0.rekeyBundle = bundle }
            }
            return 0
        case .restore(let restore):
            // A partner restored a backup: the plan is replaced from the team cloud, loaded online (SRS R11.7f).
            if !viaInbox && sender.role == .partner {
                mutate {
                    $0.cloudToLoad = true
                    $0.restoredDay = restore.day
                }
            }
            return 0
        }
    }

    // The largest stamp applied from the group, for the Wi-Fi hello.
    private func noteSeen(_ changes: [ItemChange]) {
        guard let newest = changes.map(\.stamp).max() else { return }
        if let seen = state.lastSeen, newest <= seen { return }
        mutate { $0.lastSeen = newest }
    }

    private func applySnapshotPlan(_ snapshot: SnapshotPayload, plan: PlanData) -> Int {
        if let date = snapshot.weddingDate {
            mutate { $0.weddingDateSent = max($0.weddingDateSent, date.stamp.wallMillis) }
        }
        let changes = snapshot.allChanges
        noteSeen(changes)
        let applied = plan.apply(changes, weddingDate: snapshot.weddingDate)
        updatePartnerName(plan)
        return applied
    }

    /// The first snapshot on a device that signed in to an account already
    /// in the team. It has no roster to check the sender against, so it
    /// trusts the snapshot's own roster only if that lists this member with
    /// this device's identity keys, and the sender is this member (on
    /// another device its identity key vouches for), a partner or the
    /// coordinator, signing with a device the roster vouches for.
    ///
    /// - Returns: the items changed, or nil if the snapshot isn't trusted.
    private func acceptFirstSnapshot(_ opened: OpenedEnvelope, _ snapshot: SnapshotPayload, plan: PlanData) -> Int? {
        let s = state
        guard snapshot.epoch == s.epoch, snapshot.group.method == s.group.method,
              let me = snapshot.roster.first(where: { $0.id == s.myId }),
              me.signingPub == s.signingPublic, me.agreementPub == s.agreementPublic,
              let sender = snapshot.roster.first(where: { $0.id == opened.fromID }),
              sender.id == me.id || sender.role.canEdit,
              let signingKey = sender.deviceSigningKey(opened.deviceID),
              opened.isVerified(by: signingKey)
        else { return nil }
        mutate {
            $0.roster = snapshot.roster
            $0.role = me.role
        }
        plan.fillMyName(me.name)
        return applySnapshotPlan(snapshot, plan: plan)
    }

    private func applyRoster(sender: Member, senderDevice: String, change: RosterPayload, plan: PlanData) async throws {
        switch change.action {
        case RosterPayload.add:
            guard let member = change.memberEntry, member.id != state.myId else { return }
            // Partners add anyone; the coordinator adds vendor accounts only (SRS R11.1c).
            let allowed = sender.role == .partner || (sender.role == .coordinator && member.role == .vendor)
            guard allowed else { return }
            mutate { state in
                state.roster = state.roster.filter { $0.id != member.id } + [member]
            }
        case RosterPayload.update:
            // A member changes only their own name and inbox send key.
            guard let member = change.memberEntry, member.id == sender.id else { return }
            updateMember(member.id) {
                $0.name = String(member.name.prefix(Self.maxNameCharacters))
                $0.inboxSendKey = member.inboxSendKey
            }
        case RosterPayload.remove:
            // A member saying they leave ("Leaving"); a partner's device then
            // removes them with a new group secret (removeLeavers).
            guard let member = change.memberEntry, member.id == sender.id, !state.left.contains(member.id) else { return }
            mutate { $0.left.append(member.id) }
        case RosterPayload.deviceAdd:
            // Checked in handle(): signed by the new device, certified by the member.
            guard let device = change.addedDevice, sender.role.canEdit else { return }
            updateMember(sender.id) { member in
                member.devices = member.devices.filter { $0.id != device.id } + [device]
            }
        case RosterPayload.deviceRemove:
            // The member's own other device, or a partner's for a device the server no longer lists.
            guard let memberId = change.memberID, let deviceId = change.removedDeviceID else { return }
            guard memberId == sender.id || sender.role == .partner, deviceId != senderDevice else { return }
            removeDevice(memberId: memberId, deviceId: deviceId)
        default:
            return
        }
    }

    private func removeDevice(memberId: String, deviceId: String) {
        updateMember(memberId) { member in
            member.devices.removeAll { $0.id == deviceId }
        }
    }

    private func applyInviteMessage(_ invite: InvitePayload) {
        mutate { state in
            state.invites.removeAll { $0.id == invite.id }
            if invite.state == InvitePayload.open {
                state.invites.append(OpenInvite(id: invite.id, role: invite.role, vendorId: invite.vendorId, expiresAt: invite.expiresAt))
            }
        }
    }

    // "Paired with [name]" comes from the other partner's own devices (SRS R11.5a).
    private func updatePartnerName(_ plan: PlanData) {
        guard state.role == .partner, let name = state.otherPartner?.name,
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        plan.setPartnerName(name)
    }

    // MARK: Signed-out devices and deleted accounts (SRS R12.4e, R12.7)

    /// Compares the roster with the group mailbox's member list ("A sync",
    /// step 7). A device the server no longer lists was signed out; an
    /// account it no longer lists was deleted. One partner's device acts:
    /// it sends `device-remove` for each such device, then replaces the
    /// group secret without the deleted accounts' members, keeping everyone else.
    private func checkServerMembers(_ plan: PlanData) async throws {
        guard state.removal == nil else { return }
        let mailbox = try groupSecret.mailboxID
        let members = try await groupCall { try await api.members(key: try key, mailbox: mailbox) }
        var devicesByAccount: [String: Set<String>] = [:]
        for account in members.accounts ?? [] {
            devicesByAccount[account.accountId] = Set(account.devices ?? [])
        }
        let myId = state.myId
        let goneMembers = state.roster.filter { member in
            guard let accountId = member.accountId else { return false }
            return devicesByAccount[accountId] == nil && member.id != myId
        }
        var goneDevices: [(memberId: String, deviceId: String)] = []
        for member in state.roster {
            guard let accountId = member.accountId, let listed = devicesByAccount[accountId] else { continue }
            for device in member.devices where !listed.contains(device.id) {
                goneDevices.append((member.id, device.id))
            }
        }
        if goneMembers.isEmpty && goneDevices.isEmpty { return }
        guard isActingPartner(leaving: Set(goneMembers.map(\.id)), devicesByAccount: devicesByAccount) else { return }
        for gone in goneDevices {
            try await sendToGroup(.roster(RosterPayload.removeDevice(memberID: gone.memberId, deviceID: gone.deviceId)))
            removeDevice(memberId: gone.memberId, deviceId: gone.deviceId)
        }
        // The signed-out devices still hold G; deleted accounts' members leave.
        try await startRemoval(goneMembers.map(\.id), plan: plan)
    }

    /// True if this device is the one that acts for the partners: of the
    /// partners not leaving, the one with the lowest member id, and of that
    /// partner's devices the server still lists, the lowest id. Only one
    /// device may make a new group secret at a time.
    private func isActingPartner(leaving: Set<String>, devicesByAccount: [String: Set<String>]? = nil) -> Bool {
        guard let partner = state.roster
            .filter({ $0.role == .partner && !leaving.contains($0.id) })
            .min(by: { $0.id < $1.id }),
            partner.id == state.myId
        else { return false }
        let listed = partner.accountId.flatMap { devicesByAccount?[$0] }
        let device = partner.devices.map(\.id).filter { listed?.contains($0) ?? true }.min()
        return device == state.deviceId
    }

    // MARK: Removing and leaving (SRS R11.6f)

    /// Removes `memberId` from the group: a new group secret, a new group
    /// mailbox the removed member can't use, and the old one deleted
    /// ("Removing a member"). Partners remove partners, the coordinator and
    /// viewers. Safe to repeat if it fails partway: the next sync finishes it.
    func removeMember(_ memberId: String, plan: PlanData) async throws {
        try await lock.run { () async throws -> Void in
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            guard memberId != state.myId else { throw GroupClientError.useLeave }
            // Up to date first, so the team cloud for the new mailbox is complete.
            _ = try await syncLocked(plan)
            if state.removed || state.removal != nil { return }
            guard let target = state.member(memberId) else { return }
            if target.role == .vendor { throw InviteNotAllowed(reason: .notYetSupported) }
            try await startRemoval([memberId], plan: plan)
        }
    }

    /// Leaves the group ("Leaving"). A partner or coordinator tells the group
    /// first, so a partner's device removes them; a viewer can't send, so a
    /// partner removes them from the Wedding team screen. Then this device
    /// stops reading the group mailbox; a viewer's inbox is deleted. The
    /// caller then takes the team out of the keyring and forgets its keys.
    ///
    /// - Throws: if the group couldn't be told; nothing was changed.
    func leave(plan: PlanData) async throws {
        try await lock.run { () async throws -> Void in
            if !state.removed {
                // Send this device's last changes; not needed to leave. Leaving
                // is told below, or fails there.
                _ = try? await syncLocked(plan)
            }
            if !state.removed, let mailbox = state.secret?.mailboxID {
                if state.roster.count <= 1 {
                    // The only member: the group ends with this device.
                    try? await api.deleteMailbox(key: try key, mailbox: mailbox)
                } else if state.role.canEdit, let me = state.me {
                    try await sendToGroup(.roster(try RosterPayload.of(RosterPayload.remove, me)))
                }
                if let reader = state.groupReader.flatMap({ try? GroupCrypto.unb64($0, length: idBytes) }) {
                    try? await api.removeReader(key: try key, mailbox: mailbox, reader: reader)
                }
                for mine in state.myInvites {
                    if let token = try? mine.inviteSecret.token {
                        try? await api.cancelInvite(key: try key, token: token)
                    }
                }
            }
            // A viewer's inbox, and with it its device key; an account keeps its inbox.
            if let inboxID = state.inbox?.inboxID {
                if state.accountId == nil && state.endReason != .signedOut {
                    try? await api.deleteMailbox(key: try key, mailbox: inboxID)
                } else if let reader = state.inboxReader.flatMap({ try? GroupCrypto.unb64($0, length: idBytes) }) {
                    try? await api.removeReader(key: try key, mailbox: inboxID, reader: reader)
                }
            }
            mutate {
                $0.removed = true
                $0.endReason = $0.endReason ?? .left
            }
        }
    }

    // MARK: A team no phone has the plan of (SRS R12.4b)

    /// The other accounts the server lists on the team's group mailbox, for
    /// a device that found no team cloud to load: whoever might yet have
    /// the plan. Their usernames come from the server, not the roster,
    /// which this device doesn't have.
    func otherAccounts() async throws -> [CloudAPI.MemberAccount] {
        let mailbox = try groupSecret.mailboxID
        let members = try await groupCall { try await api.members(key: try key, mailbox: mailbox) }
        let mine = state.accountId
        return (members.accounts ?? []).filter { $0.accountId != mine }
    }

    /// Gives up waiting for a plan that no phone has, so the account can
    /// start the team again ("Starting again"). With nobody else on the
    /// server's member list, the old team is deleted from the server;
    /// otherwise only this device's readers go: the account stays on the old
    /// team's member list, and a partner can remove it there. This device
    /// then forgets the team; the caller takes it out of the keyring.
    func abandon() async throws {
        try await lock.run { () async throws -> Void in
            if state.removed { return }
            var others: [CloudAPI.MemberAccount] = []
            do {
                others = try await otherAccounts()
            } catch is GroupMailboxGone {
                // Already gone, or shut to this device.
            }
            if let mailbox = state.secret?.mailboxID {
                if others.isEmpty {
                    try? await api.deleteMailbox(key: try key, mailbox: mailbox)
                } else if let reader = state.groupReader.flatMap({ try? GroupCrypto.unb64($0, length: idBytes) }) {
                    try? await api.removeReader(key: try key, mailbox: mailbox, reader: reader)
                }
            }
            // The account's inbox stays: a new team uses it too.
            if let inboxID = state.inbox?.inboxID,
               let reader = state.inboxReader.flatMap({ try? GroupCrypto.unb64($0, length: idBytes) }) {
                try? await api.removeReader(key: try key, mailbox: inboxID, reader: reader)
            }
            mutate {
                $0.removed = true
                $0.endReason = .left
            }
        }
    }

    // Members who said they leave are removed by one partner's device, so two don't do it at once.
    private func removeLeavers(_ plan: PlanData) async throws {
        guard state.role == .partner, state.removal == nil else { return }
        let leavers = state.left.filter { state.member($0) != nil }
        if leavers.isEmpty { return }
        if isActingPartner(leaving: Set(leavers)) { try await startRemoval(leavers, plan: plan) }
    }

    private func startRemoval(_ memberIds: [String], plan: PlanData) async throws {
        let roster = state.roster.filter { !memberIds.contains($0.id) }
        var readers: [String: [String: String]] = [:]
        for member in roster where member.role != .vendor {
            var devices: [String: String] = [:]
            for device in member.devices {
                devices[device.id] = GroupCrypto.b64(GroupCrypto.randomBytes(idBytes))
            }
            readers[member.id] = devices
        }
        guard let oldSecret = state.groupSecret else { throw GroupClientError.missing("group secret") }
        let removal = PendingRemoval(
            removed: memberIds,
            oldSecret: oldSecret,
            secret: GroupCrypto.b64(GroupSecret.generate().bytes),
            epoch: state.epoch + 1,
            roster: roster,
            readers: readers
        )
        mutate { $0.removal = removal }
        try await continueRemoval(removal, plan: plan)
    }

    private func continueRemoval(_ start: PendingRemoval, plan: PlanData) async throws {
        var r = start
        let newSecret = try GroupSecret(GroupCrypto.unb64(r.secret, length: secretBytes))
        let oldSecret = try GroupSecret(GroupCrypto.unb64(r.oldSecret, length: secretBytes))

        // 1–2. The new mailbox, with each remaining member's access, and a
        // reader for each of their devices.
        if !r.created {
            try await api.createMailbox(key: try key, mailbox: newSecret.mailboxID, kind: "group")
            for member in r.roster where member.id != state.myId {
                guard let role = Self.groupRole(member.role) else { continue }
                if let accountId = member.accountId {
                    try await api.grantAccount(key: try key, mailbox: newSecret.mailboxID, accountID: accountId, role: role)
                } else if let hash = member.deviceKeyHash {
                    try await api.grantKey(
                        key: try key, mailbox: newSecret.mailboxID, keyHash: try GroupCrypto.unb64(hash, length: 32), role: role
                    )
                }
            }
            for (memberId, devices) in r.readers {
                guard let member = r.roster.first(where: { $0.id == memberId }) else { continue }
                for (deviceId, reader) in devices {
                    do {
                        try await registerReader(
                            mailbox: newSecret.mailboxID, reader: try GroupCrypto.unb64(reader, length: idBytes),
                            member: member, deviceId: deviceId
                        )
                    } catch let error as ServerError where error.isConflict {
                        // That device lost its access meanwhile (signed out): it gets no reader.
                    }
                }
            }
            r.created = true
            saveRemoval(r)
        }

        // 3. The new secret to each remaining member's inbox, signed in the
        // old epoch: this member's too, for its other devices.
        if !r.switched {
            for member in r.roster {
                if member.role == .vendor || r.rekeys[member.id] != nil { continue }
                if member.id == state.myId && !member.devices.contains(where: { $0.id != state.deviceId }) { continue }
                guard let inboxID = member.inboxId.flatMap({ try? GroupCrypto.unb64($0, length: 32) }),
                      let sendKey = member.inboxSendKey.flatMap({ try? GroupCrypto.unb64($0, length: 32) })
                else {
                    r.rekeys[member.id] = ""
                    saveRemoval(r)
                    continue
                }
                let rekey = RekeyPayload(secret: r.secret, epoch: r.epoch, roster: r.roster, readers: r.readers[member.id] ?? [:])
                let body = try Envelopes.forInbox(
                    try GroupPayload.rekey(rekey).encoded(), signer: try state.signer, epoch: state.epoch,
                    inboxID: inboxID, recipientAgreementPub: try GroupCrypto.unb64(member.agreementPub)
                )
                do {
                    try await api.send(key: sendKey, mailbox: inboxID, body: body)
                } catch let error as ServerError where error.isUnauthorized || error.status == 403 || error.status == 404 {
                    // Their inbox is gone (e.g. a viewer who left): they get it over Wi-Fi, or never.
                }
                r.rekeys[member.id] = GroupCrypto.b64(body)
                saveRemoval(r)
            }

            // 4. This device moves to the new epoch.
            r.switched = true
            let removal = r
            let removed = Set(r.removed)
            let t = now()
            mutate { state in
                state.earlierSecrets.append(EarlierSecret(epoch: state.epoch, secret: removal.oldSecret, roster: state.roster))
                state.groupSecret = removal.secret
                state.epoch = removal.epoch
                state.roster = removal.roster
                state.groupReader = removal.readers[state.myId]?[state.deviceId]
                state.groupAfter = 0
                state.invites = []
                state.left.removeAll { removed.contains($0) }
                state.removal = removal
                state.cloudVersion = 0
                state.cloudPending = true
                state.cloudToLoad = false
                state.previousSecret = removal.oldSecret
                state.previousUntil = t + EnvelopeLog.keepMillis
                state.rekeyBundle = nil
            }
            log.prune(epoch: state.epoch, since: t - EnvelopeLog.keepMillis)
        }

        // 5. The team cloud for the new epoch on the new mailbox, and the old
        // mailbox's backups moved there (SRS R11.7d); the removed member can
        // read neither.
        if !r.cloudUploaded {
            guard try await updateCloud(plan) else { throw URLError(.cannotConnectToHost) }
            r.cloudUploaded = true
            saveRemoval(r)
        }
        if !r.cloudMoved {
            do {
                try await api.moveCloud(key: try key, mailbox: newSecret.mailboxID, from: oldSecret.mailboxID)
            } catch let error as ServerError where error.status == 404 {
                // The old mailbox is already gone (step 6 ran before): nothing to move.
            }
            r.cloudMoved = true
            saveRemoval(r)
        }
        // The rekeys on the new mailbox, for passing on over Wi-Fi; this phone's open invites again.
        if !r.announced {
            let sealed = r.rekeys
                .filter { !$0.value.isEmpty }
                .sorted { $0.key < $1.key }
                .map { SealedRekey(member: $0.key, sealed: $0.value) }
            let bundle = RekeyBundlePayload(epoch: r.epoch, rekeys: sealed)
            try await sendToGroup(.rekeyBundle(bundle))
            mutate { $0.rekeyBundle = bundle }
            try await announceMyInvites()
            try await replaceInboxSendKey()
            r.announced = true
            saveRemoval(r)
        }

        // 6. The old mailbox goes, and with it the removed members' access.
        do {
            try await api.deleteMailbox(key: try key, mailbox: oldSecret.mailboxID)
        } catch let error as ServerError where error.status == 404 {
            // Already gone.
        }
        mutate { $0.removal = nil }
    }

    private func saveRemoval(_ removal: PendingRemoval) {
        mutate { $0.removal = removal }
    }

    /// A remaining member's side of a removal: move to the new secret and mailbox.
    private func applyRekey(sender: Member, rekey: RekeyPayload, plan: PlanData) async throws {
        // Only partners remove partners, the coordinator and viewers (SRS R11.1c).
        guard sender.role == .partner, rekey.epoch > state.epoch,
              let me = rekey.roster.first(where: { $0.id == state.myId }),
              let newSecret = try? GroupSecret(GroupCrypto.unb64(rekey.secret, length: secretBytes))
        else { return }
        let reader: Data
        if let given = rekey.readers[state.deviceId].flatMap({ try? GroupCrypto.unb64($0, length: idBytes) }) {
            reader = given
        } else {
            reader = GroupCrypto.randomBytes(idBytes)
            _ = try await api.addReader(key: try key, mailbox: newSecret.mailboxID, reader: reader)
        }
        let t = now()
        mutate { state in
            // A partner keeps the old secret while a backup from its epoch exists (SRS R11.7g).
            if me.role == .partner, let old = state.groupSecret {
                state.earlierSecrets.append(EarlierSecret(epoch: state.epoch, secret: old, roster: state.roster))
            } else {
                state.earlierSecrets = []
            }
            state.earlierCheckedAt = 0
            state.previousSecret = state.groupSecret
            state.previousUntil = t + EnvelopeLog.keepMillis
            state.groupSecret = rekey.secret
            state.epoch = rekey.epoch
            state.roster = rekey.roster
            state.role = me.role
            state.groupReader = GroupCrypto.b64(reader)
            state.groupAfter = 0
            state.invites = []
            state.left = state.left.filter { id in rekey.roster.contains { $0.id == id } }
            // The new mailbox's team cloud is loaded at the next online sync (SRS R11.7c).
            state.cloudVersion = 0
            state.cloudPending = false
            state.cloudToLoad = true
            state.rekeyBundle = nil
            state.rekeyFollowUp = true
        }
        log.prune(epoch: state.epoch, since: t - EnvelopeLog.keepMillis)
        // Changes sent to the old mailbox may not have reached the remover:
        // send this device's from the last 30 days again (duplicates are harmless).
        if state.role.canEdit {
            let since = t - Self.resendMillis
            let recent = plan.localChanges(afterSeq: 0).changes.filter { $0.stamp.wallMillis >= since }
            for part in Self.chunk(recent) {
                try queueToGroup(.changes(ChangesPayload(changes: part)))
            }
        }
        updatePartnerName(plan)
    }

    // The rest of moving to a new epoch, online.
    private func followUpRekey() async throws {
        try await announceMyInvites()
        try await replaceInboxSendKey()
        mutate { $0.rekeyFollowUp = false }
    }

    /// After a move to a new epoch, the first of the member's devices to move
    /// replaces the inbox send key with the new epoch's, so a removed member
    /// can no longer send to the inbox. Viewers can't send the roster
    /// change, so theirs stays.
    private func replaceInboxSendKey() async throws {
        guard let me = state.me, state.role.canEdit else { return }
        let inbox = try self.inbox
        let newKey = inbox.sendKey(epoch: state.epoch)
        if me.inboxSendKey == GroupCrypto.b64(newKey) { return }
        try await api.grantKey(key: try key, mailbox: inbox.inboxID, keyHash: GroupCrypto.sha256(newKey), role: "sender")
        if let old = me.inboxSendKey.flatMap({ try? GroupCrypto.unb64($0) }) {
            try? await api.revokeKey(key: try key, mailbox: inbox.inboxID, keyHash: GroupCrypto.sha256(old))
        }
        var updated = me
        updated.inboxSendKey = GroupCrypto.b64(newKey)
        try await sendToGroup(.roster(try RosterPayload.of(RosterPayload.update, updated)))
        updateMember(me.id) { $0 = updated }
    }

    // After a move to a new epoch, the group hears again about this phone's open invites.
    private func announceMyInvites() async throws {
        let t = now()
        let open = state.myInvites.filter { $0.member == nil && $0.expiresAt > t }
        for mine in open {
            try await sendToGroup(.invite(InvitePayload(
                state: InvitePayload.open, id: mine.id, role: mine.role, vendorId: mine.vendorId, expiresAt: mine.expiresAt
            )))
        }
        let invites = open.map { OpenInvite(id: $0.id, role: $0.role, vendorId: $0.vendorId, expiresAt: $0.expiresAt) }
        mutate { $0.invites += invites }
    }

    /// Registers `reader` on `mailbox` for `member`'s device `deviceId`: this device's own, or another's.
    private func registerReader(mailbox: Data, reader: Data, member: Member, deviceId: String) async throws {
        if member.id == state.myId && deviceId == state.deviceId {
            _ = try await api.addReader(key: try key, mailbox: mailbox, reader: reader)
        } else if let accountId = member.accountId {
            _ = try await api.addReader(key: try key, mailbox: mailbox, reader: reader, forAccount: accountId, forDevice: deviceId)
        } else if let hash = member.deviceKeyHash {
            _ = try await api.addReader(key: try key, mailbox: mailbox, reader: reader, forKeyHash: try GroupCrypto.unb64(hash, length: 32))
        }
    }

    /// The server role on the group mailbox for each team role.
    private nonisolated static func groupRole(_ role: Role) -> String? {
        switch role {
        case .partner: "owner"
        case .coordinator: "writer"
        case .viewer: "reader"
        case .vendor: nil
        }
    }

    // MARK: Helpers

    private func checkMayInvite(_ s: GroupState, role: Role) throws {
        guard s.role == .partner, role != .vendor else {
            throw InviteNotAllowed(reason: role == .vendor ? .notYetSupported : .notAllowed)
        }
    }

    /// True if `role` has no room left, counting the roster and open invites
    /// (SRS R11.1b): at most two partners, one coordinator, one vendor
    /// account per vendor.
    func roleIsFull(_ s: GroupState, role: Role, vendorId: String? = nil, exceptInvite: String? = nil) -> Bool {
        let invites = s.liveInvites(now: now()).filter { $0.id != exceptInvite }
        let count = s.roster.filter { $0.role == role && (role != .vendor || $0.vendorId == vendorId) }.count +
            invites.filter { $0.role == role && (role != .vendor || $0.vendorId == vendorId) }.count
        switch role {
        case .partner: return count >= Self.maxPartners
        case .coordinator: return count >= 1
        case .vendor: return vendorId != nil && count >= 1
        case .viewer: return false
        }
    }

    private func readJoinRequest(_ mine: MyInvite, request: Data) throws -> JoinRequest {
        try GroupJSON.decode(JoinRequest.self, from: try GroupCrypto.decrypt(key: try mine.inviteSecret.key, sealed: request))
    }

    // The rest of approving, once the server has the approval: tell the
    // group, update the team cloud so its roster has the joiner, close the invite.
    private func finishApproval(_ mine: MyInvite, plan: PlanData) async throws {
        guard let member = mine.member else { return }
        try await sendToGroup(.roster(try RosterPayload.of(RosterPayload.add, member)))
        markCloudPending()
        _ = try await updateCloud(plan)
        await closeInvite(mine)
    }

    /// The whole plan and roster: the team cloud's content.
    func snapshotPayload(_ plan: PlanData) -> SnapshotPayload {
        let snapshot = plan.snapshot()
        return SnapshotPayload.of(
            group: state.group, epoch: state.epoch, roster: state.roster, changes: snapshot.changes,
            weddingDate: snapshot.weddingDate
        )
    }

    /// `payload` as an envelope on the group mailbox of the current epoch.
    func groupEnvelope(_ payload: GroupPayload) throws -> Data {
        let secret = try groupSecret
        return try Envelopes.forMailbox(
            try payload.encoded(), signer: try state.signer, epoch: state.epoch,
            mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey
        )
    }

    private func sendToGroup(_ payload: GroupPayload) async throws {
        let secret = try groupSecret
        let body = try groupEnvelope(payload)
        try await groupCall { try await api.send(key: try key, mailbox: secret.mailboxID, body: body) }
        try log.add(body, epoch: state.epoch, at: now(), mine: true, onMailbox: true)
    }

    /// Puts `payload` in the outbox, for the group mailbox at the next online
    /// sync and for Wi-Fi meanwhile.
    private func queueToGroup(_ payload: GroupPayload) throws {
        try log.add(try groupEnvelope(payload), epoch: state.epoch, at: now(), mine: true)
    }

    /// Sends the envelopes waiting in the outbox, exactly as they are: with
    /// `mineOnly`, this phone's own; otherwise also those it received over Wi-Fi.
    ///
    /// - Returns: how many were sent.
    private func sendWaiting(mineOnly: Bool) async throws -> Int {
        let secret = try groupSecret
        var sent = 0
        for entry in log.waiting(epoch: state.epoch, mineOnly: mineOnly) {
            guard let body = log.body(entry.id) else { continue }
            try await groupCall { try await api.send(key: try key, mailbox: secret.mailboxID, body: body) }
            try log.markOnMailbox(entry.id)
            sent += 1
        }
        return sent
    }

    private func markCloudPending() {
        if !state.cloudPending { mutate { $0.cloudPending = true } }
    }

    // MARK: The team cloud (SRS R11.7)

    /// Loads the team cloud and merges it into the plan by stamp, then
    /// clears `cloudToLoad` (SRS R11.7c). A copy that can't be checked yet
    /// (signed by a member this device hasn't heard of) is tried again after
    /// the group mailbox. With no copy yet, a partner's or the coordinator's
    /// device uploads one; other devices keep looking.
    ///
    /// - Returns: how many items changed.
    private func loadCloud(_ plan: PlanData) async throws -> Int {
        let mailbox = try groupSecret.mailboxID
        guard let copy = try await groupCall({ try await api.getCloud(key: try key, mailbox: mailbox) }) else {
            if state.role.canEdit && !state.roster.isEmpty { mutate { $0.cloudToLoad = false } }
            return 0
        }
        guard let applied = try mergeCloud(copy, plan: plan) else { return 0 }
        mutate {
            $0.cloudToLoad = false
            $0.cloudVersion = copy.version
        }
        return applied
    }

    /// Merges a copy of the team cloud into the plan, after checking it
    /// ("Format"). A device with only the keyring (no roster yet) trusts the
    /// copy's own roster if it lists this member with this device's identity
    /// keys and a partner's or coordinator's device it certifies signed it.
    ///
    /// - Returns: how many items changed, or nil if the copy wasn't used.
    private func mergeCloud(_ copy: CloudAPI.CloudCopy, plan: PlanData) throws -> Int? {
        let s = state
        guard copy.epoch == s.epoch, let opened = try? TeamCloud.open(copy.body, secret: try groupSecret) else { return nil }
        let snapshot = opened.snapshot
        guard snapshot.group.method == s.group.method else { return nil }
        if s.roster.isEmpty {
            guard let me = snapshot.roster.first(where: { $0.id == s.myId }),
                  me.signingPub == s.signingPublic, me.agreementPub == s.agreementPublic,
                  opened.signedByEditor(in: snapshot.roster)
            else { return nil }
            mutate {
                $0.roster = snapshot.roster
                $0.role = me.role
            }
            plan.fillMyName(me.name)
        } else {
            guard opened.signedByEditor(in: s.roster) else { return nil }
            // Members added that this device hasn't heard of yet.
            let known = Set(s.roster.map(\.id))
            let added = snapshot.roster.filter { !known.contains($0.id) && !s.left.contains($0.id) }
            if !added.isEmpty { mutate { $0.roster += added } }
        }
        return applySnapshotPlan(snapshot, plan: plan)
    }

    /// Uploads the team cloud from this device's plan, which holds every
    /// change it has fetched ("Keeping it up to date"). On `409` it merges
    /// the newer copy and tries again. If it can't (offline, or too large),
    /// the pending flag stays for the next sync.
    ///
    /// - Returns: true if the team cloud now has this device's plan.
    private func updateCloud(_ plan: PlanData) async throws -> Bool {
        guard state.role.canEdit, !state.roster.isEmpty else { return false }
        markCloudPending()
        for _ in 0..<Self.cloudAttempts {
            let secret = try groupSecret
            let body = try TeamCloud.seal(snapshotPayload(plan), signer: try state.signer, epoch: state.epoch, secret: secret)
            let base = state.cloudVersion
            let epoch = state.epoch
            do {
                let version = try await groupCall {
                    try await api.putCloud(key: try key, mailbox: secret.mailboxID, body: body, base: base, epoch: epoch)
                }
                mutate {
                    $0.cloudVersion = version
                    $0.cloudPending = false
                }
                return true
            } catch let error as ServerError {
                // Too large (413) stays pending; a changed copy (409) is merged below.
                if error.status == 413 { return false }
                if !error.isConflict { throw error }
            } catch is URLError {
                return false // no connection: tried again at the next sync
            } catch is UnreadableAnswer {
                return false
            }
            let copy: CloudAPI.CloudCopy?
            do {
                copy = try await groupCall { try await api.getCloud(key: try key, mailbox: secret.mailboxID) }
            } catch is URLError {
                return false
            } catch is UnreadableAnswer {
                return false
            }
            // A copy this device can't check is replaced by its own.
            if let copy { _ = try mergeCloud(copy, plan: plan) }
            mutate { $0.cloudVersion = copy?.version ?? 0 }
        }
        return false
    }

    /// The team cloud's daily backups, newest first (SRS R11.7f).
    func cloudBackups() async throws -> [CloudAPI.CloudBackup] {
        try await lock.run { () async throws -> [CloudAPI.CloudBackup] in
            let mailbox = try groupSecret.mailboxID
            return try await groupCall { try await api.listCloudBackups(key: try key, mailbox: mailbox) }
        }
    }

    /// True if this device has the group secret that opens `backup`: its
    /// epoch's, now or kept (SRS R11.7g).
    func canOpen(_ backup: CloudAPI.CloudBackup) -> Bool {
        backup.epoch == state.epoch || state.earlierSecrets.contains { $0.epoch == backup.epoch }
    }

    /// Restores a team cloud backup for the whole team ("Restoring a
    /// backup", SRS R11.7f). Only a partner can; the app first says that it
    /// replaces the plan for everyone, and asks to confirm.
    ///
    /// - Throws: `CloudRestoreError` if the backup can't be opened or
    ///   checked (nothing changed); `InviteNotAllowed` if this member isn't a partner.
    func restoreBackup(_ backup: CloudAPI.CloudBackup, plan: PlanData) async throws {
        try await lock.run { () async throws -> Void in
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            // Up to date first, so every item now in the plan gets its tombstone.
            _ = try await syncLocked(plan)
            if state.removed { return }
            let secret: GroupSecret
            let roster: [Member]
            if backup.epoch == state.epoch {
                secret = try groupSecret
                roster = state.roster
            } else {
                guard let earlier = state.earlierSecrets.first(where: { $0.epoch == backup.epoch }),
                      let earlierSecret = try? GroupSecret(GroupCrypto.unb64(earlier.secret, length: secretBytes))
                else { throw CloudRestoreError(reason: .noKey) }
                secret = earlierSecret
                roster = earlier.roster
            }
            let mailbox = try groupSecret.mailboxID

            // 1. Download, open with that epoch's secret, and check the signer against that epoch's roster.
            let copy = try await groupCall { try await api.downloadCloudBackup(key: try key, mailbox: mailbox, id: backup.id) }
            guard let opened = try? TeamCloud.open(copy.body, secret: secret),
                  opened.epoch == backup.epoch, opened.signedByEditor(in: roster)
            else { throw CloudRestoreError(reason: .unreadable) }

            // 2. The restored plan, with fresh stamps that win on every device:
            // every item in the backup, and a tombstone for each current item it lacks.
            let current = plan.snapshot()
            let fromBackup = opened.snapshot.allChanges
            let newest = (current.changes + fromBackup).map(\.stamp.wallMillis).max() ?? 0
            let newestDate = max(current.weddingDate?.stamp.wallMillis ?? 0, opened.snapshot.weddingDate?.stamp.wallMillis ?? 0)
            let stamp = Stamp(wallMillis: max(now(), newest + 1, newestDate + 1), counter: 0, deviceID: plan.deviceID())
            var backupItems: [String: ItemChange] = [:]
            for change in fromBackup { backupItems[Self.itemKey(change)] = change }
            var restored = backupItems.values.sorted { Self.itemKey($0) < Self.itemKey($1) }.map { change in
                var fresh = change
                fresh.stamp = stamp
                return fresh
            }
            restored += current.changes
                .filter { !$0.deleted && backupItems[Self.itemKey($0)] == nil }
                .map { ItemChange(op: ItemChange.delete, table: $0.table, key: $0.key, stamp: stamp, row: nil) }
            var date = opened.snapshot.weddingDate ?? current.weddingDate
            date?.stamp = stamp
            // Tombstones the backup doesn't have are kept, so deleted items stay deleted.
            let keptTombstones = current.changes.filter { $0.deleted && backupItems[Self.itemKey($0)] == nil }
            let snapshot = SnapshotPayload.of(
                group: state.group, epoch: state.epoch, roster: state.roster, changes: restored + keptTombstones,
                weddingDate: date
            )

            // 3. Encrypted for the current epoch, it replaces the team cloud.
            let body = try TeamCloud.seal(snapshot, signer: try state.signer, epoch: state.epoch, secret: try groupSecret)
            var version: Int64?
            for _ in 0..<Self.cloudAttempts where version == nil {
                let base = state.cloudVersion
                let epoch = state.epoch
                do {
                    version = try await groupCall {
                        try await api.restoreCloud(
                            key: try key, mailbox: mailbox, body: body, base: base, epoch: epoch, from: backup.id
                        )
                    }
                } catch let error as ServerError where error.isConflict {
                    // Changed meanwhile: the restore replaces it all the same.
                    let latest = try await groupCall { try await api.getCloud(key: try key, mailbox: mailbox) }
                    mutate { $0.cloudVersion = latest?.version ?? 0 }
                }
            }
            guard let version else { throw ServerError(status: 409) }
            mutate {
                $0.cloudVersion = version
                $0.cloudPending = false
            }
            _ = plan.apply(restored, weddingDate: date)
            noteSeen(restored)

            // 4. Everyone else loads it.
            try await sendToGroup(.restore(RestorePayload(day: backup.day, version: version)))
        }
    }

    private nonisolated static func itemKey(_ change: ItemChange) -> String {
        change.table + "\u{0}" + change.key
    }

    /// The day of the backup a partner restored, once, for the app to say so.
    func takeRestoredDay() async -> String? {
        await lock.run {
            guard let day = state.restoredDay else { return nil }
            mutate { $0.restoredDay = nil }
            return day
        }
    }

    /// Drops earlier group secrets that no team cloud backup needs any more
    /// (SRS R11.7g): after each new epoch, and once a day. Only once the
    /// server keeps its full set of backups, none from an epoch, is that
    /// epoch's surely gone; until then, its secret stays.
    private func checkEarlierSecrets() async throws {
        let t = now()
        if state.earlierSecrets.isEmpty {
            mutate { $0.earlierCheckedAt = t }
            return
        }
        let mailbox = try groupSecret.mailboxID
        let backups = try await groupCall { try await api.listCloudBackups(key: try key, mailbox: mailbox) }
        let epochs = Set(backups.map(\.epoch))
        mutate { state in
            if backups.count >= Self.cloudBackupsKept {
                state.earlierSecrets = state.earlierSecrets.filter { epochs.contains($0.epoch) }
            }
            state.earlierCheckedAt = t
        }
    }

    // MARK: Wi-Fi sync (SRS R13)

    /// The tags for a Wi-Fi sync now: the one this phone announces, with its
    /// key, and those it looks for, each with the key to connect with: the
    /// current epoch's, and for 30 days after a new one, the previous
    /// epoch's, to pass the new secret on to members who missed it.
    struct WifiKeys: Sendable {
        var announce: String
        var key: Data
        var lookFor: [String: Data]
    }

    /// Nil if this phone can't sync over Wi-Fi: no team, or no group secret.
    func wifiKeys() -> WifiKeys? {
        let s = state
        guard !s.removed, !s.roster.isEmpty, s.role != .vendor, let current = s.secret?.wifiKey else { return nil }
        let t = now()
        var lookFor: [String: Data] = [:]
        if let previous = s.previous(now: t)?.wifiKey {
            for tag in WifiTags.around(previous, now: t) { lookFor[tag] = previous }
        }
        for tag in WifiTags.around(current, now: t) { lookFor[tag] = current }
        return WifiKeys(announce: WifiTags.tag(current, hour: WifiTags.hour(t)), key: current, lookFor: lookFor)
    }

    /// Before a Wi-Fi sync: this phone's changes go into the outbox as
    /// envelopes, so they travel over Wi-Fi now and to the mailbox later;
    /// and the snapshot it may send is taken.
    func prepareWifi(plan: PlanData) async throws {
        try await lock.run { () async throws -> Void in
            guard !state.removed, state.role.canEdit, !state.roster.isEmpty else {
                wifiSnapshotCache = nil
                return
            }
            _ = try queueOwnChanges(plan)
            wifiSnapshotCache = snapshotPayload(plan)
        }
    }

    // Taken once, before connecting, under the lock.
    private var wifiSnapshotCache: SnapshotPayload?

    /// This phone's `hello` for the connection with `transcript`.
    func wifiHello(transcript: Data) throws -> WifiHello {
        let s = state
        let sig = try GroupCrypto.sign(privateDER: try GroupCrypto.unb64(s.deviceSigningPrivate), data: Self.wifiHelloLabel + transcript)
        return WifiHello(
            protocolVersion: WifiExchange.protocolVersion, memberId: s.myId, device: s.deviceId, epoch: s.epoch,
            name: s.me?.name ?? "", role: s.role, lastSeen: s.lastSeen, sig: GroupCrypto.b64(sig)
        )
    }

    /// Checks another phone's `hello`: its member is in this phone's current
    /// roster with that role, the device is that member's, and the signature
    /// of this connection's transcript verifies (SRS R13.6b). A vendor's is
    /// refused: vendors come in a later update.
    ///
    /// - Returns: the member, or nil.
    func checkWifiHello(_ hello: WifiHello, transcript: Data) -> Member? {
        let s = state
        if hello.memberId == s.myId && hello.device == s.deviceId { return nil }
        guard let member = s.member(hello.memberId), member.role == hello.role, member.role != .vendor,
              let key = member.deviceSigningKey(hello.device),
              let sig = try? GroupCrypto.unb64(hello.sig),
              GroupCrypto.verify(publicDER: key, data: Self.wifiHelloLabel + transcript, signature: sig)
        else { return nil }
        return member
    }

    /// `memberId`'s sealed rekey from the bundle, for 30 days after this phone moved to a new epoch.
    func sealedRekey(for memberId: String) -> String? {
        let s = state
        guard s.previousUntil > now(), let bundle = s.rekeyBundle, bundle.epoch == s.epoch else { return nil }
        return bundle.rekeys.first { $0.member == memberId }?.sealed
    }

    /// True if a member whose newest applied change is `lastSeen` needs the
    /// whole plan: away more than 30 days.
    func needsWifiSnapshot(lastSeen: Stamp?) -> Bool {
        guard state.role.canEdit else { return false }
        guard let lastSeen else { return true }
        return lastSeen.wallMillis < now() - EnvelopeLog.keepMillis
    }

    /// The whole plan as an envelope signed by this phone, sent over Wi-Fi
    /// only; nil if this phone can't send one.
    func wifiSnapshot() -> Data? {
        guard let snapshot = wifiSnapshotCache, snapshot.epoch == state.epoch else { return nil }
        return try? groupEnvelope(.snapshot(snapshot))
    }

    /// What one Wi-Fi connection changed here.
    struct WifiResult: Equatable, Sendable {
        var applied: Int
        var movedEpoch: Bool
    }

    /// Applies what a Wi-Fi connection brought: each envelope once, checked
    /// exactly as one from the group mailbox, and added to the log, so a
    /// partner's or the coordinator's phone sends it on at its next online
    /// sync (SRS R13.4c); the other phone's name (SRS R13.5a); or a rekey
    /// this phone missed (SRS R13.5c).
    func finishWifi(_ outcome: WifiExchange.Outcome, plan: PlanData) async throws -> WifiResult {
        try await lock.run { () async throws -> WifiResult in
            switch outcome {
            case .synced(let member, _, let name, let received):
                var applied = 0
                let epoch = state.epoch
                for body in received {
                    if state.epoch != epoch || state.removed { break }
                    if log.entry(EnvelopeLog.idOf(body)) != nil { continue }
                    // A snapshot is for this connection only: applied, never logged or sent on.
                    if isSnapshot(body) {
                        applied += max(0, try await handle(plan, body: body, viaInbox: false, viaWifi: true))
                        continue
                    }
                    let result = try await handle(plan, body: body, viaInbox: false, viaWifi: true)
                    // One not accepted over Wi-Fi is applied when it comes from the mailbox.
                    try log.add(body, epoch: epoch, at: now(), received: result != Self.notOverWifi)
                    applied += max(0, result)
                }
                updateWifiName(member: member, name: name, plan: plan)
                return WifiResult(applied: applied, movedEpoch: false)
            case .gotRekey(_, let sealed):
                let before = state.epoch
                guard let body = try? GroupCrypto.unb64(sealed) else { return WifiResult(applied: 0, movedEpoch: false) }
                if state.inbox != nil { _ = try await handle(plan, body: body, viaInbox: true) }
                return WifiResult(applied: 0, movedEpoch: state.epoch > before)
            default:
                return WifiResult(applied: 0, movedEpoch: false)
            }
        }
    }

    private func isSnapshot(_ body: Data) -> Bool {
        guard let secret = try? groupSecret,
              let opened = try? Envelopes.openMailbox(body, mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey),
              case .snapshot? = try? GroupPayload.decode(opened.inner)
        else { return false }
        return true
    }

    // Each hello updates the sender's name, as in R11.5 (SRS R13.5a).
    private func updateWifiName(member: Member, name: String, plan: PlanData) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameCharacters))
        guard let current = state.member(member.id), !trimmed.isEmpty, trimmed != current.name else { return }
        updateMember(member.id) { $0.name = trimmed }
        updatePartnerName(plan)
    }

    private func replaceInvite(_ mine: MyInvite) {
        mutate { state in
            state.myInvites = state.myInvites.map { $0.id == mine.id ? mine : $0 }
        }
    }

    // An invite of this phone's is done: forget it, and tell the group it no longer counts.
    private func closeInvite(_ mine: MyInvite) async {
        try? await sendToGroup(.invite(InvitePayload(
            state: InvitePayload.closed, id: mine.id, role: mine.role, vendorId: mine.vendorId, expiresAt: mine.expiresAt
        )))
        mutate { state in
            state.myInvites.removeAll { $0.id == mine.id }
            state.invites.removeAll { $0.id == mine.id }
        }
    }

    private func dropExpiredInvites() async {
        let t = now()
        // An approved invite is kept until its approval is finished.
        for mine in state.myInvites where mine.expiresAt <= t && mine.member == nil {
            await closeInvite(mine)
        }
        if state.invites.contains(where: { $0.expiresAt <= t }) {
            mutate { state in state.invites.removeAll { $0.expiresAt <= t } }
        }
    }

    // MARK: Without a client

    /// Splits changes into parts small enough for one message each. A
    /// single huge item still gets a part of its own.
    nonisolated static func chunk(_ changes: [ItemChange]) -> [[ItemChange]] {
        var parts: [[ItemChange]] = []
        var current: [ItemChange] = []
        var size = 0
        for change in changes {
            let bytes = (try? GroupJSON.encode(change).count) ?? 0
            if !current.isEmpty && size + bytes > maxPartBytes {
                parts.append(current)
                current = []
                size = 0
            }
            current.append(change)
            size += bytes + 1
        }
        if !current.isEmpty { parts.append(current) }
        return parts
    }

    nonisolated static func parseTime(_ iso: String) -> Int64? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: iso) { return Int64(date.timeIntervalSince1970 * 1000) }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso).map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    /// Creates a server-first group on `account`'s server, with this device's
    /// member as its first partner (SRS R11.1a, R11.1e, R12.1a): the
    /// account's inbox if it has none, the group mailbox, and a reader on
    /// each. The caller then adds the team to the keyring.
    ///
    /// - Parameter sentUpToSeq: this device's current change number: its
    ///   plan reaches joiners in the team cloud, so it isn't sent again.
    static func createServerGroup(
        account: AccountState, name: String, sentUpToSeq: Int64, now: Int64 = currentMillis()
    ) async throws -> GroupState {
        let api = CloudAPI(account.server)
        let key = try account.key
        let memberId = GroupCrypto.b64(GroupCrypto.randomBytes(idBytes))
        let identity = account.keyring.identity
        let inbox = try account.keyring.inbox
        let secret = GroupSecret.generate()

        let inboxReader = try await openInbox(api: api, key: key, inbox: inbox, epoch: 1)
        try await api.createMailbox(key: key, mailbox: secret.mailboxID, kind: "group")
        let groupReader = GroupCrypto.randomBytes(idBytes)
        _ = try await api.addReader(key: key, mailbox: secret.mailboxID, reader: groupReader)

        let device = try MemberDevice.certified(
            memberID: memberId, deviceID: account.deviceId, signingPub: account.deviceSigningPub,
            identityPrivateDER: try GroupCrypto.unb64(identity.signingPrivate), issued: now
        )
        let me = Member(
            id: memberId,
            role: .partner,
            name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameCharacters)),
            signingPub: identity.signingPub,
            agreementPub: identity.agreementPub,
            devices: [device],
            accountId: account.accountId,
            inboxId: GroupCrypto.b64(inbox.inboxID),
            inboxSendKey: GroupCrypto.b64(inbox.sendKey(epoch: 1))
        )
        return GroupState(
            group: GroupRecord(method: .serverFirst, server: account.server, createdAt: now),
            myId: memberId,
            deviceId: account.deviceId,
            role: .partner,
            signingPrivate: identity.signingPrivate,
            signingPublic: identity.signingPub,
            agreementPrivate: identity.agreementPrivate,
            agreementPublic: identity.agreementPub,
            deviceSigningPrivate: account.deviceSigningPrivate,
            deviceSigningPublic: account.deviceSigningPub,
            accountId: account.accountId,
            deviceSecret: account.deviceSecret,
            inboxSecret: account.keyring.inboxSecret,
            groupSecret: GroupCrypto.b64(secret.bytes),
            roster: [me],
            groupReader: GroupCrypto.b64(groupReader),
            inboxReader: GroupCrypto.b64(inboxReader),
            sentUpToSeq: sentUpToSeq,
            // The first team cloud (base 0) goes up at the first sync, with the plan.
            more: GroupState.More(cloudPending: true)
        )
    }

    /// The team `team` from the keyring, on a device that just signed in to
    /// an account already in it ("Signing in on a new device"). It has no
    /// roster yet: at its first sync it sends `device-add`, and the plan and
    /// roster then come from the team cloud (SRS R12.4b).
    nonisolated static func fromKeyring(account: AccountState, team: KeyringTeam) -> GroupState {
        let identity = account.keyring.identity
        return GroupState(
            group: team.group,
            myId: team.memberId,
            deviceId: account.deviceId,
            role: team.role,
            signingPrivate: identity.signingPrivate,
            signingPublic: identity.signingPub,
            agreementPrivate: identity.agreementPrivate,
            agreementPublic: identity.agreementPub,
            deviceSigningPrivate: account.deviceSigningPrivate,
            deviceSigningPublic: account.deviceSigningPub,
            accountId: account.accountId,
            deviceSecret: account.deviceSecret,
            inboxSecret: account.keyring.inboxSecret,
            groupSecret: team.secret,
            epoch: team.epoch,
            deviceAnnounced: false,
            inKeyring: true,
            more: GroupState.More(cloudToLoad: true, earlierSecrets: team.role == .partner ? team.earlierSecrets : [])
        )
    }

    /// Creates the member's personal inbox if there is none, lets holders of
    /// the send key for `epoch` send to it, and registers a reader for this
    /// device ("The request", step 5).
    ///
    /// - Parameter key: the device key: an account's device, or a viewer's.
    /// - Returns: the reader id.
    nonisolated static func openInbox(api: CloudAPI, key: Data, inbox: InboxSecret, epoch: Int) async throws -> Data {
        try await api.createMailbox(key: key, mailbox: inbox.inboxID, kind: "inbox")
        try await api.grantKey(key: key, mailbox: inbox.inboxID, keyHash: GroupCrypto.sha256(inbox.sendKey(epoch: epoch)), role: "sender")
        let reader = GroupCrypto.randomBytes(idBytes)
        _ = try await api.addReader(key: key, mailbox: inbox.inboxID, reader: reader)
        return reader
    }
}

/// Milliseconds since 1970, now.
nonisolated func currentMillis() -> Int64 {
    Int64(Date.now.timeIntervalSince1970 * 1000)
}

/// The group mailbox answered 401, 403 or 404: the group moved to a new
/// secret, or this member is no longer in it, or the team's data was deleted.
nonisolated struct GroupMailboxGone: Error {
    let status: Int
}

/// This device was signed out of its account: the server no longer knows its key (SRS R12.4e).
nonisolated struct DeviceSignedOut: Error {}

/// A team cloud backup couldn't be restored; nothing changed (SRS R10.3, R10.4).
nonisolated struct CloudRestoreError: Error {
    nonisolated enum Reason: Sendable {
        /// The group secret of the backup's epoch is no longer kept.
        case noKey
        /// It doesn't decrypt, or isn't signed by a partner's or the coordinator's device.
        case unreadable
    }

    let reason: Reason
}

/// This member may not make that invite.
nonisolated struct InviteNotAllowed: Error {
    nonisolated enum Reason: Sendable {
        /// Only partners invite; the coordinator invites vendors only (SRS R11.1c).
        case notAllowed
        /// That role is full, counting open invites (SRS R11.1b).
        case roleFull
        /// Vendor accounts come in a later step, as on Android.
        case notYetSupported
    }

    let reason: Reason
}

nonisolated enum GroupClientError: Error {
    case missing(String)
    case nobodyAsked
    case useLeave
}

/// Runs async work one piece at a time, in the order it asked.
@MainActor
final class AsyncLock {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            // The lock passes straight to the next waiter.
            waiters.removeFirst().resume()
        }
    }
}
