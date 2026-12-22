//
//  GroupClient.swift
//  Project iRockgel
//

import Foundation

/// The team's mailbox answered 401, 403 or 404: the team moved to a new
/// secret, this member is no longer in it, or its data was deleted.
struct GroupMailboxGone: Error { let status: Int }

/// A team cloud backup that can't be restored (SRS R11.7f); nothing changed.
enum CloudRestoreProblem: Error {
    /// This device no longer has the secret of the backup's epoch.
    case noKey
    /// It doesn't open, or isn't signed by a partner or the coordinator of its time.
    case unreadable
}

/// This device was signed out of its account (SRS R12.4e).
struct DeviceSignedOut: Error {}

/// This member may not make that invite.
struct InviteNotAllowed: Error, Equatable {
    enum Reason { case notAllowed, roleFull, notYetSupported }
    let reason: Reason
}

/// Runs one piece of work at a time, in the order asked.
final class AsyncLock {
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ work: () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        }
        busy = true
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        return try await work()
    }
}

/// One device's side of a server-first team (SRS R11, R12): inviting and
/// approving members, online sync and the team cloud, following
/// docs/sync-protocol.md, version 2, as Android's `GroupClient` does.
/// That document is in the Rockgel server's repository; a quoted name in a
/// comment here, such as ("A sync"), is one of its sections.
///
/// Every change to `state` is saved through `save` before the next server
/// call, so a call interrupted anywhere can be repeated.
final class GroupClient {
    private(set) var state: GroupState
    private let save: (GroupState) -> Void
    let log: EnvelopeLog
    var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    private let lock = AsyncLock()

    static let maxPartners = 2
    static let maxNameCharacters = 100
    static let inviteMillis: Int64 = 72 * 3_600_000
    private static let resendMillis: Int64 = 30 * 24 * 3_600_000
    private static let cloudAttempts = 3
    private static let dayMillis: Int64 = 24 * 3_600_000
    /// The server keeps this many team cloud backups (SRS R11.7e).
    private static let cloudBackupsKept = 3
    private static let wifiHelloLabel = Data("rockgel/wifi/hello/v1".utf8)
    /// `handle`'s answer for a message only the server may vouch for.
    private static let notOverWifi = -1
    /// `handle`'s answer over Wi-Fi for an envelope that fails its checks: not kept or sent on.
    private static let rejectedOverWifi = -2
    /// The most payload bytes in one message: a server message is at most
    /// 4 MiB, and base64 adds a third.
    private static let maxPartBytes = 2_000_000

    init(_ state: GroupState, log: EnvelopeLog = EnvelopeLog(), save: @escaping (GroupState) -> Void) {
        self.state = state
        self.log = log
        self.save = save
    }

    private func update(_ next: GroupState) {
        save(next)
        state = next
    }

    private func update(_ change: (inout GroupState) -> Void) {
        var next = state
        change(&next)
        update(next)
    }

    /// Changes the state outside the protocol, e.g. noting it's in the keyring.
    func edit(_ change: (inout GroupState) -> Void) async {
        await lock.run { update(change) }
    }

    private var api: GroupAPI {
        get throws {
            guard let server = state.group.server else { throw GroupCrypto.ProtocolError.malformed }
            return GroupAPI(server: server)
        }
    }

    private var key: Data { get throws { try required(state.device).deviceKey } }
    private var inbox: InboxSecret { get throws { try required(state.inbox) } }
    private var groupSecret: GroupSecret { get throws { try required(state.secret) } }

    private func required<T>(_ value: T?) throws -> T {
        guard let value else { throw GroupCrypto.ProtocolError.malformed }
        return value
    }

    // MARK: Inviting (SRS R11.2)

    /// Opens an invite for `role` and returns its link (SRS R11.2b).
    ///
    /// - Throws: `InviteNotAllowed` if this member may not invite that role,
    ///   or it's full, counting open invites (SRS R11.1b, R11.1c).
    func createInvite(role: TeamRole) async throws -> InviteLink {
        try await lock.run {
            guard state.group.method == .server else { throw GroupCrypto.ProtocolError.malformed }
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            guard role != .vendor else { throw InviteNotAllowed(reason: .notYetSupported) }
            if roleIsFull(role, vendorID: nil) { throw InviteNotAllowed(reason: .roleFull) }

            let secret = InviteSecret.generate()
            let expiresText = try await api.createInvite(key: key, token: secret.token)
            let expiresAt = Self.millis(fromISO: expiresText) ?? (now() + Self.inviteMillis)
            let mine = MyInvite(secret: GroupCrypto.b64(secret.bytes), role: role, expiresAt: expiresAt)
            do {
                try await sendToGroup(.invite(InvitePayload(state: InvitePayload.open, id: mine.id, role: role,
                                                            expiresAt: expiresAt)))
            } catch {
                try? await api.cancelInvite(key: key, token: secret.token)
                throw error
            }
            update {
                $0.myInvites.append(mine)
                $0.invites.append(OpenInvite(id: mine.id, role: role, expiresAt: expiresAt))
            }
            return InviteLink(server: state.group.server, role: role, secret: secret)
        }
    }

    /// Where one of this phone's invites is up to.
    enum InviteProgress: Equatable {
        case waiting
        /// Someone asked: show their name, the role and the code (SRS R11.2d).
        case requested(name: String, code: String)
        /// Approved; the joiner hasn't collected it yet.
        case approved
        /// Used, declined, cancelled or expired.
        case gone
    }

    func checkInvite(_ inviteID: String) async throws -> InviteProgress {
        try await lock.run {
            guard let mine = state.myInvites.first(where: { $0.id == inviteID }) else { return .gone }
            if mine.member != nil { return .approved }
            let status: GroupAPI.InviteStatus
            do {
                status = try await api.inviteStatus(key: key, token: mine.inviteSecret.token)
            } catch let error as GroupAPI.ServerError where error.status == 410 {
                await closeInvite(mine)
                return .gone
            }
            switch status.state {
            case "requested":
                guard let request = status.joinRequest else { return .waiting }
                let joinRequest = try readJoinRequest(mine, request)
                return .requested(name: joinRequest.name, code: mine.inviteSecret.code(request))
            case "approved":
                return .approved
            default:
                return .waiting
            }
        }
    }

    /// Approves the join request on an invite once the inviter compared the
    /// code (SRS R11.2d): gives the joiner access, sends the sealed welcome,
    /// tells the team, and updates the team cloud, from which the joiner
    /// loads the plan. Safe to repeat if it fails partway.
    @discardableResult
    func approveInvite(_ inviteID: String, plan: PlanSync) async throws -> Member {
        try await lock.run {
            guard var mine = state.myInvites.first(where: { $0.id == inviteID }) else {
                throw GroupAPI.ServerError(status: 410, message: nil)
            }
            if let member = mine.member {
                try await finishApproval(mine, plan: plan)
                return member
            }
            let token = mine.inviteSecret.token
            let status = try await api.inviteStatus(key: key, token: token)
            guard let request = status.joinRequest else { throw GroupAPI.ServerError(status: 409, message: nil) }
            let joinRequest = try readJoinRequest(mine, request)

            if mine.welcome == nil && roleIsFull(mine.role, vendorID: mine.vendorId, exceptInvite: mine.id) {
                try? await api.declineInvite(key: key, token: token)
                await closeInvite(mine)
                throw InviteNotAllowed(reason: .roleFull)
            }

            let member = try memberFromRequest(joinRequest, mine)
            let mailbox = try groupSecret.mailboxID
            switch mine.role {
            case .partner, .coordinator:
                try await api.grantAccount(key: key, mailbox, accountID: try required(member.accountId),
                                           role: mine.role == .partner ? "owner" : "writer")
            case .viewer:
                try await api.grantKey(key: key, mailbox, keyHash: try GroupCrypto.unb64(
                    try required(member.deviceKeyHash), length: 32), role: "reader")
            case .vendor:
                throw InviteNotAllowed(reason: .notYetSupported)
            }

            // A reader for the joiner's device now, so it gets every message from here on.
            let reader = try mine.reader.map { try GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
                ?? GroupCrypto.randomBytes(GroupKeys.idBytes)
            try await registerReader(mailbox, reader: reader, member: member, deviceID: member.devices[0].id)

            let roster = state.roster.filter { $0.id != member.id } + [member]
            let welcome = try mine.welcome.map { try GroupCrypto.unb64($0) } ?? GroupCrypto.seal(
                to: try GroupCrypto.unb64(member.agreementPub),
                GroupJSON.encode(Welcome(role: mine.role, group: state.group, server: state.group.server,
                                         secret: state.groupSecret, epoch: state.epoch, roster: roster,
                                         reader: GroupCrypto.b64(reader)))
            )
            mine.reader = GroupCrypto.b64(reader)
            mine.welcome = GroupCrypto.b64(welcome)
            replaceInvite(mine)

            try await api.approveInvite(key: key, token: token, welcome: welcome)
            mine.member = member
            replaceInvite(mine)
            update { $0.roster = roster }
            try await finishApproval(mine, plan: plan)
            return member
        }
    }

    /// The roster entry a join request describes. Partners and the
    /// coordinator come with an account and a device its identity key
    /// vouches for (SRS R12.1a); a viewer with its device key's hash.
    private func memberFromRequest(_ request: JoinRequest, _ mine: MyInvite) throws -> Member {
        _ = try GroupCrypto.unb64(request.memberId, length: GroupKeys.idBytes)
        var member = Member(id: request.memberId, role: mine.role,
                            name: String(request.name.prefix(Self.maxNameCharacters)),
                            signingPub: request.identitySigningPub, agreementPub: request.identityAgreementPub,
                            inboxId: request.inboxId, inboxSendKey: request.inboxSendKey, vendorId: mine.vendorId)
        if mine.role == .viewer {
            guard let hash = request.deviceKeyHash, (try? GroupCrypto.unb64(hash, length: 32)) != nil else {
                throw GroupCrypto.ProtocolError.malformed
            }
            member.deviceKeyHash = hash
            member.devices = [MemberDevice(id: request.memberId, signingPub: request.identitySigningPub)]
        } else {
            guard let accountID = request.accountId, let device = request.device else {
                throw GroupCrypto.ProtocolError.malformed
            }
            member.accountId = accountID
            member.devices = [device]
            guard device.cert != nil, device.isValid(for: member) else { throw GroupCrypto.ProtocolError.malformed }
        }
        return member
    }

    /// Declines the join request on an invite, which ends it (SRS R11.2d).
    func declineInvite(_ inviteID: String) async throws {
        try await lock.run {
            guard let mine = state.myInvites.first(where: { $0.id == inviteID }) else { return }
            do {
                try await api.declineInvite(key: key, token: mine.inviteSecret.token)
            } catch let error as GroupAPI.ServerError where error.status == 410 {}
            await closeInvite(mine)
        }
    }

    /// Cancels one of this phone's invites (SRS R11.2b).
    func cancelInvite(_ inviteID: String) async throws {
        try await lock.run {
            guard let mine = state.myInvites.first(where: { $0.id == inviteID }) else { return }
            do {
                try await api.cancelInvite(key: key, token: mine.inviteSecret.token)
            } catch let error as GroupAPI.ServerError where error.status == 410 {}
            await closeInvite(mine)
        }
    }

    // MARK: Syncing (SRS R11.4)

    /// What one sync did: how many items changed here, and how many of this phone's were sent.
    struct SyncResult: Equatable {
        var applied = 0
        var sent = 0
    }

    /// One online sync ("A sync"): sends this device's changes, then fetches,
    /// checks and applies everyone else's, from the inbox and the group
    /// mailbox, then updates the team cloud if this phone sent anything.
    ///
    /// - Throws: `DeviceSignedOut` if this device's account key no longer works.
    @discardableResult
    func sync(plan: PlanSync) async throws -> SyncResult {
        try await lock.run {
            if syncHasEnded(plan: plan) { return try await endSync(plan: plan) }
            return try await syncLocked(plan: plan)
        }
    }

    // MARK: Sync ends after the wedding (SRS R11.4f)

    /// True once a server-first team's syncing has stopped after the wedding.
    func syncHasEnded(plan: PlanSync, at date: Date = .now) -> Bool {
        !state.removed && state.group.server != nil
            && SyncEnd.hasEnded(wedding: plan.weddingDateText, extended: state.syncExtended ?? false, now: date)
    }

    /// A partner keeps syncing on for 30 more days, once: a signed
    /// `sync-extend` on the group mailbox moves every phone's end date.
    func extendSync(plan: PlanSync) async throws {
        try await lock.run {
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            guard !state.removed, state.syncExtended != true else { return }
            try await sendToGroup(.syncExtend(SyncExtendPayload(stamp: Stamp(now(), 0, state.deviceId))))
            update { $0.syncExtended = true }
        }
    }

    /// The last day is over: a final sync, then the team's data leaves the
    /// server. Partners delete the group mailbox (the team cloud and its
    /// backups go with it, SRS R11.7i), and every phone deletes its inbox.
    /// The plan stays on the phone.
    private func endSync(plan: PlanSync) async throws -> SyncResult {
        var result = SyncResult()
        if let last = try? await syncLocked(plan: plan) { result = last }
        guard !state.removed else { return result }
        if state.role == .partner, let mailbox = try? groupSecret.mailboxID {
            try? await api.deleteMailbox(key: key, mailbox)
        }
        if let inboxID = try? inbox.inboxID { try? await api.deleteMailbox(key: key, inboxID) }
        for mine in state.myInvites { try? await api.cancelInvite(key: key, token: mine.inviteSecret.token) }
        end(.syncEnded)
        return result
    }

    private func syncLocked(plan: PlanSync, retried: Bool = false) async throws -> SyncResult {
        if state.removed { return SyncResult() }
        var result = SyncResult()
        do {
            // A removal this phone started and didn't finish.
            if let removal = state.removal { try await continueRemoval(removal, plan: plan) }
            // A device new to the team says so first ("Signing in on a new device").
            if !state.deviceAnnounced { try await announceDevice() }
            // The inbox first: it may hold a new group secret.
            result.applied += try await fetchInbox(plan: plan)
            // The plan from the team cloud, after joining, signing in or a new secret (SRS R11.7c).
            if state.cloudToLoad { result.applied += try await loadCloud(plan: plan) }
            if state.rekeyFollowUp { try await followUpRekey() }
            // Approvals a dropped connection interrupted.
            for mine in state.myInvites where mine.member != nil { try await finishApproval(mine, plan: plan) }
            await dropExpiredInvites()
            if state.role.canEdit {
                // 1. The outbox.
                result.sent = try queueOwnChanges(plan: plan)
                if try await sendWaiting(mineOnly: true) > 0 { markCloudPending() }
                try await shareOwnName(plan: plan)
            }
            // 2–4. Until the roster arrives, nothing on the group mailbox can be checked.
            if !state.roster.isEmpty { result.applied += try await fetchGroup(plan: plan) }
            if state.cloudToLoad && !state.roster.isEmpty { result.applied += try await loadCloud(plan: plan) }
            // 5. What came over Wi-Fi and the mailbox doesn't have yet (SRS R13.4c).
            if state.role.canEdit, try await sendWaiting(mineOnly: false) > 0 { markCloudPending() }
            // A new phone takes the member's own name from the roster.
            if let name = state.me?.name { plan.fillMyName(name) }
            // 7. Accounts gone from the server, signed-out devices and members who left.
            if state.role == .partner && !state.roster.isEmpty {
                try await checkServerMembers(plan: plan)
                try await removeLeavers(plan: plan)
                if now() - (state.earlierCheckedAt ?? 0) >= Self.dayMillis { try await checkEarlierSecrets() }
            }
            // 8. The team cloud, if this phone sent changes, or there is none yet.
            if state.role.canEdit && !state.roster.isEmpty && (state.cloudPending || state.cloudVersion == 0) {
                try await updateCloud(plan: plan)
            }
            log.prune(epoch: state.epoch, since: now() - EnvelopeLog.keepMillis)
        } catch let gone as GroupMailboxGone {
            // The team moved to a new secret (whose rekey is now in the inbox),
            // or this member was removed, or the team's data was deleted.
            let epoch = state.epoch
            do {
                result.applied += try await fetchInbox(plan: plan)
            } catch let error as GroupAPI.ServerError where error.isUnauthorized {
                return try signedOutOrRemoved()
            }
            if state.epoch != epoch && !retried { return try await syncLocked(plan: plan, retried: true) }
            end(gone.status == 404 ? .gone : .removed)
            return result
        } catch let error as GroupAPI.ServerError where error.isUnauthorized {
            return try signedOutOrRemoved()
        }
        update { $0.lastSyncAt = now() }
        return result
    }

    // 401: the server no longer knows this device's key. An account's device
    // was signed out; a viewer's key went with its last mailbox.
    private func signedOutOrRemoved() throws -> SyncResult {
        if state.accountId != nil {
            end(.signedOut)
            throw DeviceSignedOut()
        }
        end(.removed)
        return SyncResult()
    }

    private func end(_ reason: EndReason) {
        update {
            $0.removed = true
            $0.endReason = reason
        }
    }

    /// Tells the team about this device, which signed in to an account
    /// already in it: a certificate from the member's identity key, a
    /// `device-add` on the group mailbox, and readers on the group mailbox
    /// and the inbox. The plan and roster then come from the team cloud.
    private func announceDevice() async throws {
        let mailbox = try groupSecret.mailboxID
        let groupReader = try state.groupReader.map { try GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
            ?? GroupCrypto.randomBytes(GroupKeys.idBytes)
        let inboxReader = try state.inboxReader.map { try GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
            ?? GroupCrypto.randomBytes(GroupKeys.idBytes)
        // Saved before the server calls, so a repeat uses the same ids.
        update {
            $0.groupReader = GroupCrypto.b64(groupReader)
            $0.inboxReader = GroupCrypto.b64(inboxReader)
        }
        let groupAfter = try await groupCall { try await self.api.addReader(key: self.key, mailbox, reader: groupReader) }
        let inboxAfter = try await api.addReader(key: key, inbox.inboxID, reader: inboxReader)
        let device = try MemberDevice.certified(memberID: state.myId, deviceID: state.deviceId,
                                                signingPub: state.deviceSigningPublic,
                                                identityKey: try GroupCrypto.unb64(state.signingPrivate), issued: now())
        try await sendToGroup(.roster(try .deviceAdd(memberID: state.myId, device: device)))
        update {
            $0.deviceAnnounced = true
            $0.groupAfter = max($0.groupAfter, groupAfter)
            $0.inboxAfter = max($0.inboxAfter, inboxAfter)
        }
    }

    /// Puts this phone's changes not yet sent into the outbox, as envelopes.
    ///
    /// - Returns: how many changes.
    private func queueOwnChanges(plan: PlanSync) throws -> Int {
        let local = plan.localChanges(afterSeq: state.sentUpToSeq)
        let date = local.weddingDate.flatMap { $0.stamp.wallMillis > state.weddingDateSent ? $0 : nil }
        let parts = Self.chunk(local.changes)
        if parts.isEmpty, let date {
            try queueToGroup(.changes(ChangesPayload(changes: [], weddingDate: date)))
        }
        for (index, part) in parts.enumerated() {
            try queueToGroup(.changes(ChangesPayload(changes: part, weddingDate: index == 0 ? date : nil)))
        }
        update {
            $0.sentUpToSeq = max($0.sentUpToSeq, local.upToSeq)
            $0.weddingDateSent = max($0.weddingDateSent, date?.stamp.wallMillis ?? 0)
        }
        return local.changes.count
    }

    // The user changed their own name: tell the team (SRS R11.5a). Only a
    // change counts: the name typed when joining may differ from this
    // phone's own, such as a coordinator's whose Profile has the couple's.
    private func shareOwnName(plan: PlanSync) async throws {
        guard var me = state.me else { return }
        let name = String(plan.myName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameCharacters))
        guard !name.isEmpty, name != state.profileName else { return }
        guard state.profileName != nil, name != me.name else {
            update { $0.profileName = name }
            return
        }
        me.name = name
        try await sendToGroup(.roster(try .of(RosterPayload.update, me)))
        let updated = me
        update {
            $0.roster = $0.roster.map { $0.id == updated.id ? updated : $0 }
            $0.profileName = name
        }
    }

    private func fetchGroup(plan: PlanSync) async throws -> Int {
        let secret = try groupSecret
        let epoch = state.epoch
        let reader = try state.groupReader.map { try GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
        var applied = 0
        var gapChecked = false
        while true {
            let after = state.groupAfter
            let page = try await groupCall { try await self.api.fetch(key: self.key, secret.mailboxID, after: after) }
            if !gapChecked, let first = page.messages.first, after > 0, first.seq > after + 1 {
                // Messages this device never fetched have expired: the team cloud has what they changed.
                gapChecked = true
                update { $0.cloudToLoad = true }
                applied += try await loadCloud(plan: plan)
            }
            for message in page.messages {
                // One that came over Wi-Fi first was applied then ("The log").
                if log.entry(EnvelopeLog.id(of: message.body))?.received != true {
                    applied += max(0, try await handle(plan: plan, body: message.body, viaInbox: false))
                }
                log.add(message.body, epoch: epoch, at: now(), onMailbox: true)
                if state.secret?.mailboxID != secret.mailboxID { return applied }
            }
            guard let last = page.messages.last?.seq else { break }
            if let reader {
                try await groupCall { try await self.api.ack(key: self.key, secret.mailboxID, reader: reader, upTo: last) }
            }
            update { $0.groupAfter = last }
            if !page.more { break }
        }
        return applied
    }

    /// Runs a call on the group mailbox, turning "gone" answers into `GroupMailboxGone`.
    private func groupCall<T>(_ call: () async throws -> T) async throws -> T {
        do {
            return try await call()
        } catch let error as GroupAPI.ServerError where [401, 403, 404].contains(error.status) {
            throw GroupMailboxGone(status: error.status)
        }
    }

    private func fetchInbox(plan: PlanSync) async throws -> Int {
        let inbox = try inbox
        let reader = try state.inboxReader.map { try GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
        var applied = 0
        while true {
            let page = try await api.fetch(key: key, inbox.inboxID, after: state.inboxAfter)
            for message in page.messages {
                applied += max(0, try await handle(plan: plan, body: message.body, viaInbox: true))
            }
            guard let last = page.messages.last?.seq else { break }
            if let reader { try await api.ack(key: key, inbox.inboxID, reader: reader, upTo: last) }
            update { $0.inboxAfter = last }
            if !page.more { break }
        }
        return applied
    }

    /// Checks one message and applies it. One that doesn't decrypt, isn't
    /// signed by one of a member's devices, is from another epoch, or that
    /// the sender's role may not send, is dropped (SRS R11.6e).
    ///
    /// - Returns: how many items it changed.
    private func handle(plan: PlanSync, body: Data, viaInbox: Bool, viaWifi: Bool = false) async throws -> Int {
        let s = state
        let opened: OpenedEnvelope
        do {
            if viaInbox {
                opened = try Envelopes.openInbox(body, inboxID: try inbox.inboxID,
                                                 agreementKey: try GroupCrypto.unb64(s.agreementPrivate),
                                                 agreementPub: try GroupCrypto.unb64(s.agreementPublic))
            } else {
                let secret = try groupSecret
                opened = try Envelopes.openMailbox(body, mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey)
            }
        } catch is GroupCrypto.ProtocolError {
            return viaWifi ? Self.rejectedOverWifi : 0
        }
        guard opened.epoch == s.epoch, let payload = try? Payload.decode(opened.inner) else {
            return viaWifi ? Self.rejectedOverWifi : 0
        }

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
        if viaWifi, case .roster(let roster) = payload, roster.action == RosterPayload.deviceAdd {
            return Self.notOverWifi
        }
        let signingKey: Data
        if case .roster(let roster) = payload, roster.action == RosterPayload.deviceAdd {
            // Signed by the new device itself, which its certificate vouches for.
            guard let device = roster.addedDevice, !viaInbox, roster.memberID == sender.id,
                  device.id == opened.deviceID, device.cert != nil, device.isValid(for: sender),
                  let key = try? GroupCrypto.unb64(device.signingPub)
            else { return 0 }
            signingKey = key
        } else {
            guard let key = sender.deviceSigningKey(opened.deviceID) else { return 0 }
            signingKey = key
        }
        guard opened.verified(by: signingKey) else { return viaWifi ? Self.rejectedOverWifi : 0 }

        switch payload {
        case .changes(let changes):
            guard sender.role.canEdit, !viaInbox else { return 0 }
            // A device can only send its own changes.
            let own = changes.changes.filter { $0.stamp.deviceId == opened.deviceID }
            let date = changes.weddingDate.flatMap { $0.stamp.deviceId == opened.deviceID ? $0 : nil }
            if let date { update { $0.weddingDateSent = max($0.weddingDateSent, date.stamp.wallMillis) } }
            noteSeen(own)
            return plan.apply(own, weddingDate: date)
        case .snapshot(let snapshot):
            guard sender.role.canEdit else { return 0 }
            let known = Set(state.roster.map(\.id))
            let added = snapshot.roster.filter { !known.contains($0.id) }
            if !added.isEmpty { update { $0.roster += added } }
            return applySnapshotPlan(snapshot, plan: plan)
        case .roster(let roster):
            if !viaInbox { applyRoster(sender: sender, senderDevice: opened.deviceID, roster) }
            updatePartnerName(plan: plan)
            return 0
        case .invite(let invite):
            if !viaInbox && sender.role.canEdit { applyInvite(invite) }
            return 0
        case .rekey(let rekey):
            if viaInbox { try await applyRekey(sender: sender, rekey, plan: plan) }
            return 0
        case .restore(let restore):
            // A partner restored a backup: the plan comes from the team cloud (SRS R11.7f).
            if !viaInbox && sender.role == .partner {
                update {
                    $0.cloudToLoad = true
                    $0.restoredDay = restore.day
                }
            }
            return 0
        case .rekeyBundle(let bundle):
            // Kept to pass on over Wi-Fi to a member who missed their rekey (SRS R13.5c).
            if !viaInbox && sender.role == .partner && bundle.epoch == state.epoch {
                update { $0.rekeyBundle = bundle }
            }
            return 0
        case .syncExtend:
            // Only a partner extends sync, once (SRS R11.4f, R11.6e).
            if !viaInbox && sender.role == .partner && s.syncExtended != true { update { $0.syncExtended = true } }
            return 0
        }
    }

    // The largest stamp applied from the team, for the Wi-Fi hello.
    private func noteSeen(_ changes: [ItemChange]) {
        guard let newest = changes.map(\.stamp).max() else { return }
        if state.lastSeen.map({ newest > $0 }) ?? true { update { $0.lastSeen = newest } }
    }

    private func applySnapshotPlan(_ snapshot: SnapshotPayload, plan: PlanSync) -> Int {
        if let date = snapshot.weddingDate {
            update { $0.weddingDateSent = max($0.weddingDateSent, date.stamp.wallMillis) }
        }
        let changes = snapshot.allChanges
        noteSeen(changes)
        let applied = plan.apply(changes, weddingDate: snapshot.weddingDate)
        updatePartnerName(plan: plan)
        return applied
    }

    /// The first snapshot on a device that signed in to an account already
    /// in the team: trusted only if its roster lists this member with this
    /// device's identity keys, and the sender is this member or an editor,
    /// signing with a device the roster vouches for.
    private func acceptFirstSnapshot(_ opened: OpenedEnvelope, _ snapshot: SnapshotPayload, plan: PlanSync) -> Int? {
        let s = state
        guard snapshot.epoch == s.epoch, snapshot.group.method == s.group.method,
              let me = snapshot.roster.first(where: { $0.id == s.myId }),
              me.signingPub == s.signingPublic, me.agreementPub == s.agreementPublic,
              let sender = snapshot.roster.first(where: { $0.id == opened.fromID }),
              sender.id == me.id || sender.role.canEdit,
              let key = sender.deviceSigningKey(opened.deviceID), opened.verified(by: key)
        else { return nil }
        update {
            $0.roster = snapshot.roster
            $0.role = me.role
        }
        plan.fillMyName(me.name)
        return applySnapshotPlan(snapshot, plan: plan)
    }

    private func applyRoster(sender: Member, senderDevice: String, _ change: RosterPayload) {
        switch change.action {
        case RosterPayload.add:
            guard let member = change.memberEntry, member.id != state.myId else { return }
            // Partners add anyone; the coordinator adds vendor accounts only (SRS R11.1c).
            guard sender.role == .partner || (sender.role == .coordinator && member.role == .vendor) else { return }
            update { $0.roster = $0.roster.filter { $0.id != member.id } + [member] }
        case RosterPayload.update:
            // A member changes only their own name and inbox send key.
            guard let member = change.memberEntry, member.id == sender.id else { return }
            update {
                $0.roster = $0.roster.map { entry in
                    guard entry.id == member.id else { return entry }
                    var updated = entry
                    updated.name = String(member.name.prefix(Self.maxNameCharacters))
                    updated.inboxSendKey = member.inboxSendKey
                    return updated
                }
            }
        case RosterPayload.remove:
            // A member saying they leave; a partner's device then removes them.
            guard let member = change.memberEntry, member.id == sender.id, !state.left.contains(member.id) else { return }
            update { $0.left.append(member.id) }
        case RosterPayload.deviceAdd:
            // Checked in handle(): signed by the new device, certified by the member.
            guard let device = change.addedDevice, sender.role.canEdit else { return }
            update {
                $0.roster = $0.roster.map { entry in
                    guard entry.id == sender.id else { return entry }
                    var updated = entry
                    updated.devices = entry.devices.filter { $0.id != device.id } + [device]
                    return updated
                }
            }
        case RosterPayload.deviceRemove:
            // The member's own other device, or a partner's for a device the server no longer lists.
            guard let memberID = change.memberID, let deviceID = change.removedDeviceID,
                  memberID == sender.id || sender.role == .partner, deviceID != senderDevice
            else { return }
            update {
                $0.roster = $0.roster.map { entry in
                    guard entry.id == memberID else { return entry }
                    var updated = entry
                    updated.devices.removeAll { $0.id == deviceID }
                    return updated
                }
            }
        default:
            return
        }
    }

    private func applyInvite(_ invite: InvitePayload) {
        update {
            $0.invites.removeAll { $0.id == invite.id }
            if invite.state == InvitePayload.open {
                $0.invites.append(OpenInvite(id: invite.id, role: invite.role, vendorId: invite.vendorId,
                                             expiresAt: invite.expiresAt))
            }
        }
    }

    // "Paired with [name]" comes from the other partner's own devices (SRS R11.5a).
    private func updatePartnerName(plan: PlanSync) {
        guard state.role == .partner, let name = state.otherPartner?.name, !name.isEmpty else { return }
        plan.setPartnerName(name)
    }

    /// A new group secret after a partner removed someone (SRS R11.6f).
    private func applyRekey(sender: Member, _ rekey: RekeyPayload, plan: PlanSync) async throws {
        // Only partners remove partners, the coordinator and viewers (SRS R11.1c).
        guard sender.role == .partner, rekey.epoch > state.epoch,
              let me = rekey.roster.first(where: { $0.id == state.myId }),
              let bytes = try? GroupCrypto.unb64(rekey.secret, length: GroupKeys.secretBytes)
        else { return }
        let newSecret = GroupSecret(bytes: bytes)
        var reader = rekey.readers[state.deviceId].flatMap { try? GroupCrypto.unb64($0, length: GroupKeys.idBytes) }
        if reader == nil {
            let made = GroupCrypto.randomBytes(GroupKeys.idBytes)
            _ = try await api.addReader(key: key, newSecret.mailboxID, reader: made)
            reader = made
        }
        let old = state
        update {
            $0.groupSecret = rekey.secret
            $0.epoch = rekey.epoch
            $0.roster = rekey.roster
            $0.role = me.role
            $0.groupReader = reader.map(GroupCrypto.b64)
            $0.groupAfter = 0
            $0.invites = []
            $0.left = old.left.filter { id in rekey.roster.contains { $0.id == id } }
            // The new mailbox's team cloud is loaded at the next online sync (SRS R11.7c).
            $0.cloudVersion = 0
            $0.cloudPending = false
            $0.cloudToLoad = true
            // A partner keeps the old secret while a backup from its epoch exists (SRS R11.7g).
            if me.role == .partner, let oldSecret = old.groupSecret {
                $0.earlierSecrets = (old.earlierSecrets ?? [])
                    + [EarlierSecret(epoch: old.epoch, secret: oldSecret, roster: old.roster)]
            } else {
                $0.earlierSecrets = nil
            }
            $0.earlierCheckedAt = 0
            $0.previousSecret = old.groupSecret
            $0.previousUntil = now() + EnvelopeLog.keepMillis
            $0.rekeyBundle = nil
            $0.rekeyFollowUp = true
        }
        log.prune(epoch: state.epoch, since: now() - EnvelopeLog.keepMillis)
        // Changes sent to the old mailbox may not have reached the remover:
        // this device's from the last 30 days go again (duplicates are harmless).
        if state.role.canEdit {
            let since = now() - Self.resendMillis
            let recent = plan.localChanges(afterSeq: 0).changes.filter { $0.stamp.wallMillis >= since }
            for part in Self.chunk(recent) { try queueToGroup(.changes(ChangesPayload(changes: part))) }
        }
        updatePartnerName(plan: plan)
    }

    // The rest of moving to a new epoch, online.
    private func followUpRekey() async throws {
        // The team hears again about this phone's open invites.
        let t = now()
        let open = state.myInvites.filter { $0.member == nil && $0.expiresAt > t }
        for mine in open {
            try await sendToGroup(.invite(InvitePayload(state: InvitePayload.open, id: mine.id, role: mine.role,
                                                        vendorId: mine.vendorId, expiresAt: mine.expiresAt)))
        }
        update {
            $0.invites += open.map { OpenInvite(id: $0.id, role: $0.role, vendorId: $0.vendorId, expiresAt: $0.expiresAt) }
        }
        // A removed member can no longer send to the inbox: the new epoch's key replaces the old.
        if var me = state.me, state.role.canEdit {
            let inbox = try inbox
            let newKey = inbox.sendKey(epoch: state.epoch)
            if me.inboxSendKey != GroupCrypto.b64(newKey) {
                try await api.grantKey(key: key, inbox.inboxID, keyHash: GroupCrypto.sha256(newKey), role: "sender")
                if let old = me.inboxSendKey, let oldKey = try? GroupCrypto.unb64(old) {
                    try? await api.revokeKey(key: key, inbox.inboxID, keyHash: GroupCrypto.sha256(oldKey))
                }
                me.inboxSendKey = GroupCrypto.b64(newKey)
                try await sendToGroup(.roster(try .of(RosterPayload.update, me)))
                let updated = me
                update { $0.roster = $0.roster.map { $0.id == updated.id ? updated : $0 } }
            }
        }
        update { $0.rekeyFollowUp = false }
    }

    // MARK: Wi-Fi sync (SRS R13)

    /// The tags for a Wi-Fi sync now: the one this phone announces, with its
    /// key, and those it looks for, each with the key to connect with: the
    /// current epoch's, and for 30 days after a new one, the previous
    /// epoch's, to pass the new secret on to members who missed it.
    struct WifiKeys {
        let announce: String
        let key: Data
        let lookFor: [String: Data]
    }

    /// Nil if this phone can't sync over Wi-Fi: no team, no group secret, or
    /// online sync has stopped after the wedding (SRS R13.4e).
    func wifiKeys(plan: PlanSync) -> WifiKeys? {
        let s = state
        guard !s.removed, !s.roster.isEmpty, s.role != .vendor, let current = s.secret?.wifiKey,
              !syncHasEnded(plan: plan)
        else { return nil }
        let t = now()
        var lookFor: [String: Data] = [:]
        for tag in WifiTags.around(key: current, now: t) { lookFor[tag] = current }
        if let previous = s.previousSecret, s.previousUntil > t,
           let bytes = try? GroupCrypto.unb64(previous, length: GroupKeys.secretBytes) {
            let key = GroupSecret(bytes: bytes).wifiKey
            for tag in WifiTags.around(key: key, now: t) { lookFor[tag] = key }
        }
        return WifiKeys(announce: WifiTags.tag(key: current, hour: WifiTags.hour(t)), key: current, lookFor: lookFor)
    }

    /// Before a Wi-Fi sync: this phone's changes go into the outbox as
    /// envelopes, so they travel over Wi-Fi now and to the mailbox later,
    /// and a snapshot is ready for a member away a long time.
    func prepareWifi(plan: PlanSync) async throws {
        try await lock.run {
            let s = state
            guard !s.removed, s.role.canEdit, !s.roster.isEmpty else {
                wifiSnapshotCache = nil
                return
            }
            _ = try queueOwnChanges(plan: plan)
            wifiSnapshotCache = snapshotPayload(plan: plan)
        }
    }

    private var wifiSnapshotCache: SnapshotPayload?

    /// This phone's `hello` for the connection with `transcript`.
    func wifiHello(transcript: Data) throws -> WifiHello {
        let s = state
        let sig = try GroupCrypto.sign(privateKey: try GroupCrypto.unb64(s.deviceSigningPrivate),
                                       Self.wifiHelloLabel + transcript)
        return WifiHello(protocolVersion: WifiExchange.protocolVersion, memberId: s.myId, device: s.deviceId,
                         epoch: s.epoch, name: s.me?.name ?? "", role: s.role, lastSeen: s.lastSeen,
                         sig: GroupCrypto.b64(sig))
    }

    /// Checks another phone's `hello`: its member is in this phone's current
    /// roster with that role, the device is that member's, and the signature
    /// of this connection's transcript verifies (SRS R13.6b). A vendor's is
    /// refused: vendors come in a later update.
    ///
    /// - Returns: the member, or nil.
    func checkWifiHello(_ hello: WifiHello, transcript: Data) -> Member? {
        let s = state
        guard !(hello.memberId == s.myId && hello.device == s.deviceId),
              let member = s.member(hello.memberId), member.role == hello.role, member.role != .vendor,
              let key = member.deviceSigningKey(hello.device),
              let sig = try? GroupCrypto.unb64(hello.sig),
              GroupCrypto.verify(publicKey: key, Self.wifiHelloLabel + transcript, signature: sig)
        else { return nil }
        return member
    }

    /// `memberID`'s sealed rekey from the bundle, for 30 days after this phone moved to a new epoch.
    func sealedRekey(for memberID: String) -> String? {
        let s = state
        guard s.previousUntil > now(), let bundle = s.rekeyBundle, bundle.epoch == s.epoch else { return nil }
        return bundle.rekeys.first { $0.member == memberID }?.sealed
    }

    /// True if a member whose newest applied change is `lastSeen` needs the whole plan: away more than 30 days.
    func needsWifiSnapshot(_ lastSeen: Stamp?) -> Bool {
        guard state.role.canEdit else { return false }
        guard let lastSeen else { return true }
        return lastSeen.wallMillis < now() - EnvelopeLog.keepMillis
    }

    /// The whole plan as an envelope signed by this phone, sent over Wi-Fi only; nil if this phone can't send one.
    func wifiSnapshot() -> Data? {
        guard let snapshot = wifiSnapshotCache, snapshot.epoch == state.epoch else { return nil }
        return try? groupEnvelope(.snapshot(snapshot))
    }

    /// What one Wi-Fi connection changed here.
    struct WifiResult {
        var applied = 0
        var movedEpoch = false
    }

    /// Applies what a Wi-Fi connection brought: each envelope once, checked
    /// exactly as one from the group mailbox, and added to the log, so a
    /// partner's or the coordinator's phone sends it on at its next online
    /// sync (SRS R13.4c); the other phone's name (SRS R13.5a); or a rekey
    /// this phone missed (SRS R13.5c).
    func finishWifi(_ outcome: WifiExchange.Outcome, plan: PlanSync) async -> WifiResult {
        await lock.run {
            switch outcome {
            case .synced(let member, _, let name, let received):
                var result = WifiResult()
                let epoch = state.epoch
                for body in received {
                    if state.epoch != epoch || state.removed { break }
                    if log.entry(EnvelopeLog.id(of: body)) != nil { continue }
                    // One that fails its checks is dropped, not logged, so it is never sent on.
                    guard let handled = try? await handle(plan: plan, body: body, viaInbox: false, viaWifi: true),
                          handled != Self.rejectedOverWifi
                    else { continue }
                    // A snapshot is for this connection only: applied, never logged or sent on.
                    if isSnapshot(body) {
                        result.applied += max(0, handled)
                        continue
                    }
                    // One not accepted over Wi-Fi is applied when it comes from the mailbox.
                    // It is already there (the other phone fetched it), so it isn't sent on:
                    // the server, not this phone, vouches for it.
                    let refused = handled == Self.notOverWifi
                    log.add(body, epoch: epoch, at: now(), received: !refused, onMailbox: refused)
                    result.applied += max(0, handled)
                }
                updateWifiName(member, name: name, plan: plan)
                return result
            case .gotRekey(_, let sealed):
                let before = state.epoch
                guard let body = try? GroupCrypto.unb64(sealed) else { return WifiResult() }
                _ = try? await handle(plan: plan, body: body, viaInbox: true)
                return WifiResult(applied: 0, movedEpoch: state.epoch > before)
            default:
                return WifiResult()
            }
        }
    }

    private func isSnapshot(_ body: Data) -> Bool {
        guard let secret = try? groupSecret,
              let opened = try? Envelopes.openMailbox(body, mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey),
              case .snapshot? = try? Payload.decode(opened.inner)
        else { return false }
        return true
    }

    // Each hello updates the sender's name, as in SRS R11.5 (SRS R13.5a).
    private func updateWifiName(_ member: Member, name: String, plan: PlanSync) {
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameCharacters))
        guard let current = state.member(member.id), !trimmed.isEmpty, trimmed != current.name else { return }
        update {
            $0.roster = $0.roster.map { entry in
                guard entry.id == member.id else { return entry }
                var renamed = entry
                renamed.name = trimmed
                return renamed
            }
        }
        updatePartnerName(plan: plan)
    }

    // MARK: Removing (SRS R11.6f)

    /// On a partner's device ("A sync", step 7): accounts the group mailbox
    /// no longer lists have left (deleted, SRS R12.7), and devices it no
    /// longer lists were signed out (SRS R12.4e). One partner's device acts:
    /// it sends `device-remove` for each gone device, then moves the team to
    /// a new secret without them.
    private func checkServerMembers(plan: PlanSync) async throws {
        guard state.removal == nil, let mailbox = try? groupSecret.mailboxID else { return }
        let members = try await groupCall { try await self.api.members(key: self.key, mailbox) }
        var devicesByAccount: [String: Set<String>] = [:]
        for account in members.accounts ?? [] { devicesByAccount[account.accountId] = Set(account.devices ?? []) }
        let s = state
        // A list without this phone's own account can't be right: remove no one on it.
        guard let mine = s.accountId, devicesByAccount[mine] != nil else { return }
        let goneMembers = s.roster.filter {
            guard let account = $0.accountId else { return false }
            return devicesByAccount[account] == nil && $0.id != s.myId
        }
        var goneDevices: [(member: String, device: String)] = []
        for member in s.roster {
            guard let account = member.accountId, let listed = devicesByAccount[account] else { continue }
            for device in member.devices where !listed.contains(device.id) { goneDevices.append((member.id, device.id)) }
        }
        guard !goneMembers.isEmpty || !goneDevices.isEmpty,
              isActingPartner(leaving: Set(goneMembers.map(\.id)), devicesByAccount: devicesByAccount)
        else { return }
        for gone in goneDevices {
            try await sendToGroup(.roster(.deviceRemove(memberID: gone.member, deviceID: gone.device)))
            update {
                $0.roster = $0.roster.map { entry in
                    guard entry.id == gone.member else { return entry }
                    var updated = entry
                    updated.devices.removeAll { $0.id == gone.device }
                    return updated
                }
            }
        }
        // The signed-out devices still hold the secret; deleted accounts' members leave.
        try await startRemoval(goneMembers.map(\.id), plan: plan)
    }

    /// True if this device acts for the partners: of the partners not
    /// leaving, the one with the lowest member id, and of that partner's
    /// devices the server still lists, the lowest id. Only one device may
    /// make a new group secret at a time.
    private func isActingPartner(leaving: Set<String>, devicesByAccount: [String: Set<String>]? = nil) -> Bool {
        let s = state
        guard let partner = s.roster.filter({ $0.role == .partner && !leaving.contains($0.id) }).min(by: { $0.id < $1.id }),
              partner.id == s.myId
        else { return false }
        let listed = partner.accountId.flatMap { devicesByAccount?[$0] }
        let device = partner.devices.filter { listed?.contains($0.id) ?? true }.map(\.id).min()
        return device == s.deviceId
    }

    /// Removes `memberID` from the team: a new group secret, a new group
    /// mailbox the removed member can't use, and the old one deleted
    /// ("Removing a member"). Only a partner can. Safe to repeat if it fails
    /// partway: the next sync finishes it.
    func removeMember(_ memberID: String, plan: PlanSync) async throws {
        try await lock.run {
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            guard memberID != state.myId else { return }
            // Up to date first, so the team cloud for the new mailbox is complete.
            _ = try await syncLocked(plan: plan)
            guard !state.removed, state.removal == nil, let target = state.member(memberID) else { return }
            if target.role == .vendor { throw InviteNotAllowed(reason: .notYetSupported) }
            try await startRemoval([memberID], plan: plan)
        }
    }

    // Members who said they leave are removed by one partner's device, so two don't do it at once.
    private func removeLeavers(plan: PlanSync) async throws {
        guard state.role == .partner, state.removal == nil else { return }
        let leavers = state.left.filter { state.member($0) != nil }
        guard !leavers.isEmpty, isActingPartner(leaving: Set(leavers)) else { return }
        try await startRemoval(leavers, plan: plan)
    }

    private func startRemoval(_ memberIDs: [String], plan: PlanSync) async throws {
        let roster = state.roster.filter { !memberIDs.contains($0.id) }
        var readers: [String: [String: String]] = [:]
        for member in roster where member.role != .vendor {
            readers[member.id] = Dictionary(uniqueKeysWithValues: member.devices.map {
                ($0.id, GroupCrypto.b64(GroupCrypto.randomBytes(GroupKeys.idBytes)))
            })
        }
        let removal = PendingRemoval(removed: memberIDs, oldSecret: try required(state.groupSecret),
                                     secret: GroupCrypto.b64(GroupKeys.newSecret()), epoch: state.epoch + 1,
                                     roster: roster, readers: readers)
        update { $0.removal = removal }
        try await continueRemoval(removal, plan: plan)
    }

    private func continueRemoval(_ start: PendingRemoval, plan: PlanSync) async throws {
        var r = start
        let newSecret = GroupSecret(bytes: try GroupCrypto.unb64(r.secret, length: GroupKeys.secretBytes))
        let oldSecret = GroupSecret(bytes: try GroupCrypto.unb64(r.oldSecret, length: GroupKeys.secretBytes))
        func save(_ next: PendingRemoval) {
            r = next
            update { $0.removal = next }
        }

        // 1–2. The new mailbox, with each remaining member's access, and a reader for each of their devices.
        if !r.created {
            try await api.createMailbox(key: key, newSecret.mailboxID, kind: "group")
            for member in r.roster where member.id != state.myId {
                guard let role = Self.groupRole(member.role) else { continue }
                if let account = member.accountId {
                    try await api.grantAccount(key: key, newSecret.mailboxID, accountID: account, role: role)
                } else if let hash = member.deviceKeyHash {
                    try await api.grantKey(key: key, newSecret.mailboxID,
                                           keyHash: try GroupCrypto.unb64(hash, length: 32), role: role)
                }
            }
            for (memberID, devices) in r.readers {
                guard let member = r.roster.first(where: { $0.id == memberID }) else { continue }
                for (deviceID, reader) in devices {
                    do {
                        try await registerReader(newSecret.mailboxID,
                                                 reader: try GroupCrypto.unb64(reader, length: GroupKeys.idBytes),
                                                 member: member, deviceID: deviceID)
                    } catch let error as GroupAPI.ServerError where error.isConflict {
                        // That device lost its access meanwhile (signed out): it gets no reader.
                    }
                }
            }
            var next = r
            next.created = true
            save(next)
        }

        // 3. The new secret to each remaining member's inbox, signed in the
        // old epoch: this member's too, for its other devices.
        if !r.switched {
            for member in r.roster where member.role != .vendor && r.rekeys[member.id] == nil {
                if member.id == state.myId && !member.devices.contains(where: { $0.id != state.deviceId }) { continue }
                guard let inboxID = member.inboxId.flatMap({ try? GroupCrypto.unb64($0, length: 32) }),
                      let sendKey = member.inboxSendKey.flatMap({ try? GroupCrypto.unb64($0, length: 32) }),
                      let agreement = try? GroupCrypto.unb64(member.agreementPub)
                else {
                    var next = r
                    next.rekeys[member.id] = ""
                    save(next)
                    continue
                }
                let payload = RekeyPayload(secret: r.secret, epoch: r.epoch, roster: r.roster,
                                           readers: r.readers[member.id] ?? [:])
                let body = try Envelopes.forInbox(try Payload.rekey(payload).encoded(), signer: state.signer,
                                                  epoch: state.epoch, inboxID: inboxID,
                                                  recipientAgreementPub: agreement)
                do {
                    _ = try await api.send(key: sendKey, inboxID, body: body)
                } catch let error as GroupAPI.ServerError where [401, 403, 404].contains(error.status) {
                    // Their inbox is gone (e.g. a viewer who left): they get it over Wi-Fi, or never.
                }
                var next = r
                next.rekeys[member.id] = GroupCrypto.b64(body)
                save(next)
            }

            // 4. This device moves to the new epoch.
            r.switched = true
            let old = state
            let moved = r
            update {
                $0.groupSecret = moved.secret
                $0.epoch = moved.epoch
                $0.roster = moved.roster
                $0.groupReader = moved.readers[old.myId]?[old.deviceId]
                $0.groupAfter = 0
                $0.invites = []
                $0.left = old.left.filter { !moved.removed.contains($0) }
                $0.removal = moved
                $0.cloudVersion = 0
                $0.cloudPending = true
                $0.cloudToLoad = false
                $0.earlierSecrets = (old.earlierSecrets ?? [])
                    + [EarlierSecret(epoch: old.epoch, secret: moved.oldSecret, roster: old.roster)]
                $0.earlierCheckedAt = 0
                $0.previousSecret = moved.oldSecret
                $0.previousUntil = now() + EnvelopeLog.keepMillis
                $0.rekeyBundle = nil
            }
            log.prune(epoch: state.epoch, since: now() - EnvelopeLog.keepMillis)
        }

        // 5. The team cloud for the new epoch on the new mailbox, and the old
        // mailbox's backups moved there (SRS R11.7d); the removed member can read neither.
        if !r.cloudUploaded {
            guard try await updateCloud(plan: plan) else { throw GroupAPI.ConnectionError() }
            var next = r
            next.cloudUploaded = true
            save(next)
        }
        if !r.cloudMoved {
            do {
                try await api.moveCloud(key: key, newSecret.mailboxID, from: oldSecret.mailboxID)
            } catch let error as GroupAPI.ServerError where error.status == 404 {
                // The old mailbox is already gone (step 6 ran before): nothing to move.
            }
            var next = r
            next.cloudMoved = true
            save(next)
        }
        // The rekeys on the new mailbox, for passing on over Wi-Fi; this phone's open invites again.
        if !r.announced {
            let bundle = RekeyBundlePayload(epoch: r.epoch, rekeys: r.rekeys.filter { !$0.value.isEmpty }
                .sorted { $0.key < $1.key }.map { SealedRekey(member: $0.key, sealed: $0.value) })
            try await sendToGroup(.rekeyBundle(bundle))
            update { $0.rekeyBundle = bundle }
            try await followUpRekey()
            var next = r
            next.announced = true
            save(next)
        }

        // 6. The old mailbox goes, and with it the removed members' access.
        do {
            try await api.deleteMailbox(key: key, oldSecret.mailboxID)
        } catch let error as GroupAPI.ServerError where error.status == 404 {}
        update { $0.removal = nil }
    }

    /// The server role on the group mailbox for each team role.
    private static func groupRole(_ role: TeamRole) -> String? {
        switch role {
        case .partner: "owner"
        case .coordinator: "writer"
        case .viewer: "reader"
        case .vendor: nil
        }
    }

    // MARK: Leaving

    /// Leaves the team ("Leaving"). A partner or coordinator tells the team
    /// first, so a partner's device removes them. Then this device stops
    /// reading the group mailbox; a viewer's inbox is deleted. The caller
    /// then takes the team out of the keyring and forgets it.
    func leave(plan: PlanSync) async throws {
        try await lock.run {
            if !state.removed {
                // This device's last changes; not needed to leave.
                _ = try? await syncLocked(plan: plan)
            }
            if !state.removed {
                if state.roster.count <= 1 {
                    // The only member: the team ends with this device.
                    try? await api.deleteMailbox(key: key, try groupSecret.mailboxID)
                } else if state.role.canEdit, let me = state.me {
                    try await sendToGroup(.roster(try .of(RosterPayload.remove, me)))
                }
                if let reader = state.groupReader.flatMap({ try? GroupCrypto.unb64($0) }) {
                    try? await api.removeReader(key: key, try groupSecret.mailboxID, reader: reader)
                }
                for mine in state.myInvites { try? await api.cancelInvite(key: key, token: mine.inviteSecret.token) }
            }
            // A viewer's inbox, and with it its device key; an account keeps its inbox.
            if state.accountId == nil && state.endReason != .signedOut {
                try? await api.deleteMailbox(key: key, try inbox.inboxID)
            } else if let reader = state.inboxReader.flatMap({ try? GroupCrypto.unb64($0) }) {
                try? await api.removeReader(key: key, try inbox.inboxID, reader: reader)
            }
            update {
                $0.removed = true
                $0.endReason = $0.endReason ?? .left
            }
        }
    }

    // MARK: Helpers

    /// True if `role` has no room left, counting the roster and open invites
    /// (SRS R11.1b): at most two partners, one coordinator, one vendor account per vendor.
    func roleIsFull(_ role: TeamRole, vendorID: String?, exceptInvite: String? = nil) -> Bool {
        let invites = state.liveInvites(now: now()).filter { $0.id != exceptInvite }
        let count = state.roster.count { $0.role == role && (role != .vendor || $0.vendorId == vendorID) }
            + invites.count { $0.role == role && (role != .vendor || $0.vendorId == vendorID) }
        switch role {
        case .partner: return count >= Self.maxPartners
        case .coordinator: return count >= 1
        case .vendor: return vendorID != nil && count >= 1
        case .viewer: return false
        }
    }

    private func readJoinRequest(_ mine: MyInvite, _ request: Data) throws -> JoinRequest {
        try GroupJSON.decode(GroupCrypto.decrypt(key: mine.inviteSecret.key, request), as: JoinRequest.self)
    }

    /// Registers `reader` on `mailbox` for `member`'s device `deviceID`.
    private func registerReader(_ mailbox: Data, reader: Data, member: Member, deviceID: String) async throws {
        if member.id == state.myId && deviceID == state.deviceId {
            _ = try await api.addReader(key: key, mailbox, reader: reader)
        } else if let accountID = member.accountId {
            _ = try await api.addReader(key: key, mailbox, reader: reader, forAccount: accountID, forDevice: deviceID)
        } else if let hash = member.deviceKeyHash {
            _ = try await api.addReader(key: key, mailbox, reader: reader,
                                        forKeyHash: try GroupCrypto.unb64(hash, length: 32))
        }
    }

    // The rest of approving, once the server has the approval: tell the
    // team, update the team cloud so its roster has the joiner, close the invite.
    private func finishApproval(_ mine: MyInvite, plan: PlanSync) async throws {
        guard let member = mine.member else { return }
        try await sendToGroup(.roster(try .of(RosterPayload.add, member)))
        markCloudPending()
        try await updateCloud(plan: plan)
        await closeInvite(mine)
    }

    /// The whole plan and roster: the team cloud's content.
    func snapshotPayload(plan: PlanSync) -> SnapshotPayload {
        let snapshot = plan.snapshot()
        return SnapshotPayload(group: state.group, epoch: state.epoch, roster: state.roster,
                               changes: snapshot.changes, weddingDate: snapshot.weddingDate)
    }

    /// `payload` as an envelope on the group mailbox of the current epoch.
    func groupEnvelope(_ payload: Payload) throws -> Data {
        let secret = try groupSecret
        return try Envelopes.forMailbox(payload.encoded(), signer: state.signer, epoch: state.epoch,
                                        mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey)
    }

    private func sendToGroup(_ payload: Payload) async throws {
        let secret = try groupSecret
        let body = try groupEnvelope(payload)
        try await groupCall { _ = try await self.api.send(key: self.key, secret.mailboxID, body: body) }
        log.add(body, epoch: state.epoch, at: now(), mine: true, onMailbox: true)
    }

    /// Puts `payload` in the outbox, for the group mailbox at the next online sync.
    private func queueToGroup(_ payload: Payload) throws {
        log.add(try groupEnvelope(payload), epoch: state.epoch, at: now(), mine: true)
    }

    /// Sends the envelopes waiting in the outbox exactly as they are.
    private func sendWaiting(mineOnly: Bool) async throws -> Int {
        let secret = try groupSecret
        var sent = 0
        for entry in log.waiting(epoch: state.epoch, mineOnly: mineOnly) {
            guard let body = log.body(entry.id) else { continue }
            try await groupCall { _ = try await self.api.send(key: self.key, secret.mailboxID, body: body) }
            log.markOnMailbox(entry.id)
            sent += 1
        }
        return sent
    }

    private func markCloudPending() {
        if !state.cloudPending { update { $0.cloudPending = true } }
    }

    private func replaceInvite(_ mine: MyInvite) {
        update { $0.myInvites = $0.myInvites.map { $0.id == mine.id ? mine : $0 } }
    }

    // An invite of this phone's is done: forget it, and tell the team it no longer counts.
    private func closeInvite(_ mine: MyInvite) async {
        try? await sendToGroup(.invite(InvitePayload(state: InvitePayload.closed, id: mine.id, role: mine.role,
                                                     vendorId: mine.vendorId, expiresAt: mine.expiresAt)))
        update {
            $0.myInvites.removeAll { $0.id == mine.id }
            $0.invites.removeAll { $0.id == mine.id }
        }
    }

    private func dropExpiredInvites() async {
        let t = now()
        // An approved invite is kept until its approval is finished.
        for mine in state.myInvites where mine.expiresAt <= t && mine.member == nil { await closeInvite(mine) }
        if state.invites.contains(where: { $0.expiresAt <= t }) {
            update { $0.invites.removeAll { $0.expiresAt <= t } }
        }
    }

    // MARK: The team cloud (SRS R11.7)

    /// Loads the team cloud and merges it into the plan by stamp (SRS R11.7c).
    private func loadCloud(plan: PlanSync) async throws -> Int {
        let mailbox = try groupSecret.mailboxID
        guard let copy = try await groupCall({ try await self.api.getCloud(key: self.key, mailbox) }) else {
            if state.role.canEdit && !state.roster.isEmpty { update { $0.cloudToLoad = false } }
            return 0
        }
        guard let applied = mergeCloud(copy, plan: plan) else { return 0 }
        update {
            $0.cloudToLoad = false
            $0.cloudVersion = copy.version
        }
        return applied
    }

    /// Merges a copy of the team cloud into the plan, after checking it.
    ///
    /// - Returns: how many items changed, or nil if the copy wasn't used.
    private func mergeCloud(_ copy: GroupAPI.CloudCopy, plan: PlanSync) -> Int? {
        let s = state
        guard copy.epoch == s.epoch, let secret = s.secret,
              let opened = try? TeamCloud.open(copy.body, secret: secret),
              opened.snapshot.group.method == s.group.method
        else { return nil }
        let snapshot = opened.snapshot
        if s.roster.isEmpty {
            guard let me = snapshot.roster.first(where: { $0.id == s.myId }),
                  me.signingPub == s.signingPublic, me.agreementPub == s.agreementPublic,
                  opened.signedByEditor(in: snapshot.roster)
            else { return nil }
            update {
                $0.roster = snapshot.roster
                $0.role = me.role
            }
            plan.fillMyName(me.name)
        } else {
            guard opened.signedByEditor(in: s.roster) else { return nil }
            let known = Set(s.roster.map(\.id))
            let added = snapshot.roster.filter { !known.contains($0.id) && !s.left.contains($0.id) }
            if !added.isEmpty { update { $0.roster += added } }
        }
        return applySnapshotPlan(snapshot, plan: plan)
    }

    /// Uploads the team cloud from this device's plan. On 409 it merges the
    /// newer copy and tries again; offline, it stays pending for the next sync.
    @discardableResult
    private func updateCloud(plan: PlanSync) async throws -> Bool {
        guard state.role.canEdit, !state.roster.isEmpty else { return false }
        markCloudPending()
        for _ in 0..<Self.cloudAttempts {
            let secret = try groupSecret
            let body = try TeamCloud.seal(snapshotPayload(plan: plan), signer: state.signer, epoch: state.epoch,
                                          secret: secret)
            let base = state.cloudVersion
            let epoch = state.epoch
            do {
                let version = try await groupCall {
                    try await self.api.putCloud(key: self.key, secret.mailboxID, body: body, base: base, epoch: epoch)
                }
                update {
                    $0.cloudVersion = version
                    $0.cloudPending = false
                }
                return true
            } catch let error as GroupAPI.ServerError {
                // Too large (413) stays pending; a changed copy (409) is merged below.
                guard error.isConflict else {
                    if error.status == 413 { return false }
                    throw error
                }
            } catch is GroupAPI.ConnectionError {
                return false
            }
            let copy: GroupAPI.CloudCopy?
            do {
                copy = try await groupCall { try await self.api.getCloud(key: self.key, secret.mailboxID) }
            } catch is GroupAPI.ConnectionError {
                return false
            }
            // A copy this device can't check is replaced by its own.
            if let copy { _ = mergeCloud(copy, plan: plan) }
            update { $0.cloudVersion = copy?.version ?? 0 }
        }
        return false
    }

    // MARK: Team cloud backups (SRS R11.7f, R11.7g)

    /// The server's daily backups of the team cloud, newest first.
    func cloudBackups() async throws -> [GroupAPI.CloudBackup] {
        try await lock.run {
            let mailbox = try groupSecret.mailboxID
            return try await groupCall { try await self.api.cloudBackups(key: self.key, mailbox) }
                .sorted { ($0.day ?? "") > ($1.day ?? "") }
        }
    }

    /// True if this device has the group secret that opens `backup`: its epoch's, now or kept (SRS R11.7g).
    func canOpen(_ backup: GroupAPI.CloudBackup) -> Bool {
        guard let epoch = backup.epoch else { return false }
        return epoch == state.epoch || (state.earlierSecrets ?? []).contains { $0.epoch == epoch }
    }

    /// Restores a team cloud backup for the whole team ("Restoring a
    /// backup", SRS R11.7f). Only a partner can; the app first says that it
    /// replaces the plan for everyone, and asks to confirm.
    ///
    /// - Throws: `CloudRestoreProblem` if the backup can't be opened or checked; nothing changes.
    func restoreBackup(_ backup: GroupAPI.CloudBackup, plan: PlanSync) async throws {
        try await lock.run {
            guard state.role == .partner else { throw InviteNotAllowed(reason: .notAllowed) }
            // Up to date first, so every item now in the plan gets its tombstone.
            _ = try await syncLocked(plan: plan)
            guard !state.removed else { return }
            guard let epoch = backup.epoch else { throw CloudRestoreProblem.unreadable }
            let secret: GroupSecret
            let roster: [Member]
            if epoch == state.epoch {
                secret = try groupSecret
                roster = state.roster
            } else {
                guard let earlier = (state.earlierSecrets ?? []).first(where: { $0.epoch == epoch }),
                      let bytes = try? GroupCrypto.unb64(earlier.secret, length: GroupKeys.secretBytes)
                else { throw CloudRestoreProblem.noKey }
                secret = GroupSecret(bytes: bytes)
                roster = earlier.roster
            }
            // 1. Download, open with that epoch's secret, and check the signer against that epoch's roster.
            let mailbox = try groupSecret.mailboxID
            let copy = try await groupCall {
                try await self.api.downloadCloudBackup(key: self.key, mailbox, id: backup.id)
            }
            guard let opened = try? TeamCloud.open(copy.body, secret: secret), opened.epoch == epoch,
                  opened.signedByEditor(in: roster)
            else { throw CloudRestoreProblem.unreadable }

            // 2. The restored plan, with fresh stamps that win on every device:
            // every item in the backup, and a tombstone for each current item it lacks.
            let (restored, date, kept) = Self.restoredPlan(current: plan.snapshot(), backup: opened.snapshot,
                                                           now: now(), deviceID: plan.deviceID)
            let snapshot = SnapshotPayload(group: state.group, epoch: state.epoch, roster: state.roster,
                                           changes: restored + kept, weddingDate: date)

            // 3. Encrypted for the current epoch, it replaces the team cloud.
            let body = try TeamCloud.seal(snapshot, signer: state.signer, epoch: state.epoch, secret: try groupSecret)
            var version: Int64?
            for _ in 0..<Self.cloudAttempts where version == nil {
                let base = state.cloudVersion
                let currentEpoch = state.epoch
                do {
                    version = try await groupCall {
                        try await self.api.restoreCloud(key: self.key, mailbox, body: body, base: base,
                                                        epoch: currentEpoch, from: backup.id)
                    }
                } catch let error as GroupAPI.ServerError where error.isConflict {
                    // Changed meanwhile: the restore replaces it all the same.
                    let latest = try await groupCall { try await self.api.getCloud(key: self.key, mailbox) }
                    update { $0.cloudVersion = latest?.version ?? 0 }
                }
            }
            guard let restoredVersion = version else { throw GroupAPI.ServerError(status: 409, message: nil) }
            update {
                $0.cloudVersion = restoredVersion
                $0.cloudPending = false
            }
            _ = plan.apply(restored, weddingDate: date)
            noteSeen(restored)

            // 4. Everyone else loads it.
            try await sendToGroup(.restore(RestorePayload(day: backup.day ?? "", version: restoredVersion)))
        }
    }

    /// The plan a restore makes: every item in `backup`, and a tombstone for
    /// each current item it lacks, all with one fresh stamp newer than any
    /// so far, so they win on every phone. Current tombstones the backup
    /// doesn't have are kept as they are, so deleted items stay deleted.
    ///
    /// - Returns: the restamped changes, the wedding date, and the tombstones kept.
    static func restoredPlan(current: LocalChanges, backup: SnapshotPayload, now: Int64, deviceID: String)
        -> (changes: [ItemChange], weddingDate: WeddingDateValue?, kept: [ItemChange]) {
        let backupChanges = backup.allChanges
        let newest = (current.changes + backupChanges).map(\.stamp.wallMillis).max() ?? 0
        let newestDate = max(current.weddingDate?.stamp.wallMillis ?? 0, backup.weddingDate?.stamp.wallMillis ?? 0)
        let stamp = Stamp(max(now, newest + 1, newestDate + 1), 0, deviceID)
        func id(_ change: ItemChange) -> String { change.table + "\u{1}" + change.key }
        var fromBackup: [String: ItemChange] = [:]
        for change in backupChanges { fromBackup[id(change)] = change }
        var restored = fromBackup.values.sorted { id($0) < id($1) }.map { change -> ItemChange in
            var fresh = change
            fresh.stamp = stamp
            return fresh
        }
        for change in current.changes where !change.isDelete && fromBackup[id(change)] == nil {
            restored.append(ItemChange(op: ItemChange.delete, table: change.table, key: change.key, stamp: stamp,
                                       row: nil))
        }
        var date = backup.weddingDate ?? current.weddingDate
        date?.stamp = stamp
        let kept = current.changes.filter { $0.isDelete && fromBackup[id($0)] == nil }
        return (restored, date, kept)
    }

    /// The day of the backup a partner restored, once, for the app to say so.
    func takeRestoredDay() async -> String? {
        await lock.run {
            let day = state.restoredDay
            if day != nil { update { $0.restoredDay = nil } }
            return day
        }
    }

    /// Drops earlier group secrets no team cloud backup needs any more
    /// (SRS R11.7g): after each new epoch, and once a day. Only once the
    /// server keeps its full set of backups, none from an epoch, is that epoch's surely gone.
    private func checkEarlierSecrets() async throws {
        let t = now()
        guard let earlier = state.earlierSecrets, !earlier.isEmpty else {
            update { $0.earlierCheckedAt = t }
            return
        }
        let mailbox = try groupSecret.mailboxID
        let backups = try await groupCall { try await self.api.cloudBackups(key: self.key, mailbox) }
        let epochs = Set(backups.compactMap(\.epoch))
        let keep = backups.count >= Self.cloudBackupsKept ? earlier.filter { epochs.contains($0.epoch) } : earlier
        update {
            $0.earlierSecrets = keep
            $0.earlierCheckedAt = t
        }
    }

    // MARK: Making and finding teams

    /// Splits changes into parts small enough for one message each.
    static func chunk(_ changes: [ItemChange]) -> [[ItemChange]] {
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

    static func millis(fromISO text: String) -> Int64? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
        return date.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    /// Creates a server-first team on `account`'s server, with this device's
    /// member as its first partner (SRS R11.1a, R11.1e, R12.1a): the
    /// account's inbox if it has none, the group mailbox, and a reader on
    /// each. The caller then adds the team to the keyring.
    ///
    /// - Parameter sentUpToSeq: this phone's change number: its plan reaches
    ///   joiners in the team cloud, so it isn't sent again.
    static func createServerGroup(account: AccountState, name: String, sentUpToSeq: Int64,
                                  now: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) async throws -> GroupState {
        guard let identity = account.keyring.identity, let inboxBytes = account.keyring.inboxSecret else {
            throw GroupCrypto.ProtocolError.malformed
        }
        let api = GroupAPI(server: account.server)
        let memberID = GroupKeys.newID()
        let inbox = InboxSecret(bytes: inboxBytes)
        let secret = GroupSecret(bytes: GroupKeys.newSecret())

        let inboxReader = try await openInbox(api, key: account.key, inbox: inbox, epoch: 1)
        try await api.createMailbox(key: account.key, secret.mailboxID, kind: "group")
        let groupReader = GroupCrypto.randomBytes(GroupKeys.idBytes)
        _ = try await api.addReader(key: account.key, secret.mailboxID, reader: groupReader)

        let device = try MemberDevice.certified(memberID: memberID, deviceID: account.deviceID,
                                                signingPub: GroupCrypto.b64(account.deviceSigningPublic),
                                                identityKey: identity.signingPrivate, issued: now)
        let me = Member(id: memberID, role: .partner,
                        name: String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameCharacters)),
                        signingPub: GroupCrypto.b64(identity.signingPublic),
                        agreementPub: GroupCrypto.b64(identity.agreementPublic), devices: [device],
                        accountId: account.accountID, inboxId: GroupCrypto.b64(inbox.inboxID),
                        inboxSendKey: GroupCrypto.b64(inbox.sendKey(epoch: 1)))
        var state = baseState(account: account, group: GroupRecord(method: .server, server: account.server, createdAt: now),
                              memberID: memberID, role: .partner, secret: GroupCrypto.b64(secret.bytes))
        state.roster = [me]
        state.groupReader = GroupCrypto.b64(groupReader)
        state.inboxReader = GroupCrypto.b64(inboxReader)
        state.sentUpToSeq = sentUpToSeq
        // The first team cloud (base 0) goes up at the first sync, with the plan.
        state.cloudPending = true
        return state
    }

    /// The team `team` from the keyring, on a device that just signed in to
    /// an account already in it ("Signing in on a new device", SRS R12.4b).
    /// It has no roster yet: at its first sync it sends `device-add`, and
    /// the plan and roster then come from the team cloud.
    static func fromKeyring(account: AccountState, team: KeyringTeam) throws -> GroupState {
        var state = try required(baseState(account: account, group: team.group, memberID: team.memberId,
                                           role: team.role, secret: team.secret))
        state.epoch = team.epoch
        if team.role == .partner, let earlier = team.earlierSecrets, !earlier.isEmpty { state.earlierSecrets = earlier }
        state.deviceAnnounced = false
        state.inKeyring = true
        state.cloudToLoad = true
        return state
    }

    private static func required<T>(_ value: T?) throws -> T {
        guard let value else { throw GroupCrypto.ProtocolError.malformed }
        return value
    }

    private static func baseState(account: AccountState, group: GroupRecord, memberID: String, role: TeamRole,
                                  secret: String?) -> GroupState {
        let identity = account.keyring.identity
        return GroupState(
            group: group, myId: memberID, deviceId: account.deviceID, role: role,
            signingPrivate: GroupCrypto.b64(identity?.signingPrivate ?? Data()),
            signingPublic: GroupCrypto.b64(identity?.signingPublic ?? Data()),
            agreementPrivate: GroupCrypto.b64(identity?.agreementPrivate ?? Data()),
            agreementPublic: GroupCrypto.b64(identity?.agreementPublic ?? Data()),
            deviceSigningPrivate: GroupCrypto.b64(account.deviceSigningPrivate),
            deviceSigningPublic: GroupCrypto.b64(account.deviceSigningPublic),
            accountId: account.accountID, deviceSecret: GroupCrypto.b64(account.deviceSecret),
            inboxSecret: GroupCrypto.b64(account.keyring.inboxSecret ?? Data()), groupSecret: secret
        )
    }

    /// Creates the member's inbox if there is none, lets holders of the send
    /// key for `epoch` send to it, and registers a reader for this device.
    ///
    /// - Returns: the reader id.
    static func openInbox(_ api: GroupAPI, key: Data, inbox: InboxSecret, epoch: Int) async throws -> Data {
        try await api.createMailbox(key: key, inbox.inboxID, kind: "inbox")
        try await api.grantKey(key: key, inbox.inboxID, keyHash: GroupCrypto.sha256(inbox.sendKey(epoch: epoch)),
                               role: "sender")
        let reader = GroupCrypto.randomBytes(GroupKeys.idBytes)
        _ = try await api.addReader(key: key, inbox.inboxID, reader: reader)
        return reader
    }
}
