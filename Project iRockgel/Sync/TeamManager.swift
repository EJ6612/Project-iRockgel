//
//  TeamManager.swift
//  Project iRockgel
//

import Foundation
import Observation
import SwiftData

/// Sharing the plan with the wedding team through the Rockgel server (SRS
/// R11, R12): creating a team, inviting, joining and syncing. One per app,
/// for the Wedding team screen and the wedding-day background syncs.
/// Partners and the coordinator take part with the account in
/// `AccountManager`; viewers with this device alone.
///
/// The protocol itself is in `GroupClient` and `GroupJoin`; this connects
/// it to SwiftData, the Keychain and the screens.
@Observable
@MainActor
final class TeamManager {
    static let shared = TeamManager()

    /// This phone's team, or nil.
    private(set) var group: GroupState?
    /// A join waiting for the inviter, or nil.
    private(set) var pendingJoin: PendingJoin?

    /// A step is under way (creating, inviting, approving, syncing…).
    private(set) var isBusy = false
    /// The last step's problem, in words for the user.
    var problem: String?
    /// Something to tell the user that isn't a problem.
    var notice: String?
    /// Where each of this phone's invites is up to, by invite id.
    private(set) var invites: [String: GroupClient.InviteProgress] = [:]
    /// How many items the last sync changed here.
    private(set) var lastSyncChanges: Int?
    /// An invite link opened from outside the app, for the Wedding team screen.
    var incomingLink: String?

    /// True for a coordinator or viewer: their profile is just their own
    /// name, because the couple's names and the date are the team's.
    var isNameOnly: Bool {
        guard let group, !group.removed else { return false }
        return group.role != .partner
    }

    /// False for a viewer, who sees the plan but can't change it (SRS R11.1d).
    var canEdit: Bool {
        guard let group, !group.removed else { return true }
        return group.role.canEdit
    }

    private let steps = AsyncLock()
    @ObservationIgnored private var client: GroupClient?
    @ObservationIgnored private var planData: SwiftDataPlan?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var screensWatching = 0
    @ObservationIgnored private var scanSoon: Task<Void, Never>?
    @ObservationIgnored private var saveObserver: NSObjectProtocol?

    private var accounts: AccountManager { .shared }

    private static let pollSeconds = 5.0
    private static let visibleSyncAfterMillis: Int64 = 60_000
    private static let goneInvite = "That invite was declined, cancelled, used or has expired. Ask for a new one."

    private init() {
        group = SharingStore.loadGroup()
        pendingJoin = SharingStore.loadPendingJoin()
        // The user's edits are noted with the time they were saved, so the
        // most recent change wins (SRS R11.4e).
        saveObserver = NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { TeamManager.shared.planSaved() }
        }
    }

    private var plan: SwiftDataPlan {
        if let planData { return planData }
        let made = SwiftDataPlan(context: AppModelContainer.shared.mainContext)
        planData = made
        return made
    }

    /// True while this phone is in a wedding team it hasn't been removed from.
    var inTeam: Bool {
        guard let group else { return false }
        return !group.removed
    }

    private func planSaved() {
        guard inTeam, !plan.isApplying else { return }
        scanSoon?.cancel()
        scanSoon = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, inTeam, !plan.isApplying else { return }
            plan.scan()
        }
    }

    // MARK: Saving

    private func saveGroup(_ state: GroupState?) {
        SharingStore.saveGroup(state)
        group = state
    }

    private func savePendingJoin(_ pending: PendingJoin?) {
        SharingStore.savePendingJoin(pending)
        pendingJoin = pending
    }

    // The team is gone from this phone: no more Wi-Fi syncs with it, and its envelopes go.
    private func clearGroup() {
        teamWifi.stop()
        saveGroup(nil)
        client = nil
        EnvelopeLog(directory: Self.logDirectory).clear()
    }

    private func clientFor(_ state: GroupState) -> GroupClient {
        if let client, client.state.myId == state.myId, client.state.group == state.group {
            return client
        }
        let made = GroupClient(state, save: { [weak self] next in self?.saveGroup(next) }, log: logFor(state))
        client = made
        return made
    }

    // The envelope log ("The log") of this phone's team, kept on this phone
    // only, out of iCloud backups. A new team starts with an empty one.
    private static var logDirectory: URL {
        var url = URL.applicationSupportDirectory.appending(path: "group-log", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    private func logFor(_ state: GroupState) -> EnvelopeLog {
        let directory = Self.logDirectory
        let team = "\(state.group.server ?? "")|\(state.group.createdAt)|\(state.myId)"
        let marker = directory.appending(path: "team")
        let log = EnvelopeLog(directory: directory)
        if (try? String(contentsOf: marker, encoding: .utf8)) != team {
            log.clear()
            try? team.write(to: marker, atomically: true, encoding: .utf8)
        }
        return log
    }

    private func currentClient() -> GroupClient? {
        group.map(clientFor)
    }

    /// Runs `work` as one step: marks the screen busy, and turns a failure
    /// into a problem.
    ///
    /// - Parameter quiet: a check the screen makes by itself: not shown as
    ///   busy, and a dropped connection isn't reported (the next check repeats it).
    /// - Returns: false if it failed.
    @discardableResult
    private func step(quiet: Bool = false, _ work: () async throws -> Void) async -> Bool {
        await steps.run {
            if !quiet {
                isBusy = true
                problem = nil
            }
            defer {
                if !quiet { isBusy = false }
            }
            do {
                try await work()
                return true
            } catch is CancellationError {
                return false
            } catch {
                if !quiet || error is SharingProblem { problem = describe(error) }
                return false
            }
        }
    }

    func dismissProblem() {
        problem = nil
        notice = nil
    }

    // MARK: Creating a team (SRS R11.1a)

    /// Checks that `server` is a Rockgel server this app can use (SRS R11.11b).
    private func checkServer(_ server: String) async throws {
        let info = try await CloudAPI(server).info()
        guard info.service == CloudAPI.service else { throw SharingProblem("That address isn't a Rockgel server.") }
        guard info.apiVersion == CloudAPI.apiVersion else {
            throw SharingProblem("That server needs a different version of Rockgel. Check for an update.")
        }
    }

    /// Creates a team on the account's server, with this device's member as
    /// its first partner (SRS R12.1a: partners have accounts).
    func createGroup() async {
        await step { try await createGroupLocked() }
    }

    private func createGroupLocked() async throws {
        guard group == nil else { return }
        guard let account = accounts.account else { throw SharingProblem("Sign in or create an account first.") }
        try await checkServer(account.server)
        // This phone's plan so far reaches joiners in the team cloud.
        let upToSeq = plan.localChanges(afterSeq: Int64.max).upToSeq
        let state = try await GroupClient.createServerGroup(account: account, name: plan.myName(), sentUpToSeq: upToSeq)
        saveGroup(state)
        try await keepInKeyring()
    }

    // MARK: Starting again: a team no phone has the plan of (SRS R12.4b)

    /// For a phone waiting for its team's plan: the usernames of the team's
    /// other accounts, who might still have it. Nil while the server can't be reached.
    func othersInWaitingTeam() async -> [String]? {
        guard let client = currentClient(), client.state.roster.isEmpty else { return nil }
        guard let others = try? await client.otherAccounts() else { return nil }
        return others.map { $0.username ?? "Someone" }
    }

    /// Gives up on a team whose plan no phone has, and starts it again on
    /// this phone: the old team leaves the keyring, and a partner gets a new
    /// team with this phone in it, to invite the others to again. A
    /// coordinator needs a new invite instead, so is left with no team.
    func startTeamAgain() async {
        await step {
            guard let client = currentClient() else { return }
            let state = client.state
            guard state.roster.isEmpty else { return } // The plan came after all.
            guard let account = accounts.account else { throw SharingProblem("Sign in first.") }
            try await client.abandon()
            let updated = try await Accounts.updateKeyring(account) { $0.withoutTeam(server: state.group.server, memberID: state.myId) }
            accounts.saveAccount(updated)
            clearGroup()
            invites = [:]
            if state.role == .partner { try await createGroupLocked() }
        }
    }

    // MARK: Inviting (SRS R11.2)

    /// Opens an invite for `role`; the screen shows its link from the team's state.
    func createInvite(_ role: Role) async {
        await step { _ = try await currentClient()?.createInvite(role: role) }
    }

    /// Checks this phone's invites for join requests.
    func refreshInvites() async {
        await step { try await checkInvites() }
    }

    private func checkInvites() async throws {
        guard let client = currentClient() else { return }
        var progress: [String: GroupClient.InviteProgress] = [:]
        for mine in client.state.myInvites {
            let answer = try await client.checkInvite(mine.id)
            if answer != .gone { progress[mine.id] = answer }
        }
        invites = progress
    }

    /// Approves the join request on `inviteId`, once the user compared the code (SRS R11.2d).
    func approve(_ inviteId: String) async {
        await step {
            try await currentClient()?.approveInvite(inviteId, plan: plan)
            try await checkInvites()
        }
    }

    func decline(_ inviteId: String) async {
        await step {
            try await currentClient()?.declineInvite(inviteId)
            try await checkInvites()
        }
    }

    func cancelInvite(_ inviteId: String) async {
        await step {
            try await currentClient()?.cancelInvite(inviteId)
            try await checkInvites()
        }
    }

    /// The link to share for one of this phone's invites.
    func inviteLink(_ inviteId: String) -> String? {
        guard let group, let mine = group.myInvites.first(where: { $0.id == inviteId }),
              let secret = try? mine.inviteSecret
        else { return nil }
        return InviteLink(server: group.group.server, role: mine.role, secret: secret).link
    }

    // MARK: Joining (SRS R11.2c)

    /// Asks to join with a pasted or opened invite link.
    ///
    /// - Parameter name: the name to show the inviter; nil for the profile's.
    @discardableResult
    func startJoin(_ linkText: String, name: String? = nil) async -> Bool {
        await step {
            if group != nil { throw SharingProblem("This phone is already in a wedding team.") }
            if pendingJoin != nil { return }
            guard let link = InviteLink.parse(linkText) else {
                throw SharingProblem("That isn't a Rockgel invite link. Copy the whole link and try again.")
            }
            guard let server = link.server else {
                throw SharingProblem("Joining a Wi-Fi-only team comes in a later update of Rockgel.")
            }
            // Partners and the coordinator join with an account (SRS R12.1a); viewers without.
            var account: AccountState?
            if link.needsAccount {
                guard let signedIn = accounts.account else {
                    throw SharingProblem("This invite is for a \(roleWord(link.role)): sign in or create an account first.")
                }
                if signedIn.server != server {
                    // An account stays on its server, and a team is on one server (SRS R11.11d).
                    throw SharingProblem(
                        "This invite is for a team on \(serverName(server)), but your account is on " +
                            "\(serverName(signedIn.server)). Sign out, then sign in or create an account on " +
                            "\(serverName(server))."
                    )
                }
                // The copy here may be out of date: the team may have been left, or joined, on another device.
                let fresh = try await Accounts.refreshKeyring(signedIn)
                if fresh != signedIn { accounts.saveAccount(fresh) }
                if !fresh.keyring.teams.isEmpty {
                    Task { await adoptKeyring(fresh) } // after this step: the team comes to this phone
                    throw SharingProblem("Your account is already in a wedding team, so it's being added to this phone.")
                }
                account = fresh
            }
            let typedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let pending: PendingJoin
            do {
                pending = try await GroupJoin.start(
                    link: link, name: typedName.isEmpty ? plan.myName() : typedName,
                    deviceId: plan.deviceID(), account: account
                )
            } catch let error as ServerError where error.isGone {
                throw SharingProblem(Self.goneInvite)
            }
            savePendingJoin(pending)
        }
    }

    /// Checks whether the inviter answered; on approval, saves the team and syncs.
    func checkJoin() async {
        await step { try await pollJoin() }
    }

    private func pollJoin() async throws {
        guard let pending = pendingJoin else { return }
        switch try await GroupJoin.poll(pending) {
        case .waiting:
            return
        case .gone:
            await GroupJoin.abandon(pending)
            savePendingJoin(nil)
            throw SharingProblem(Self.goneInvite)
        case .approved(let state):
            // What this phone already had is sent to the team as its own changes.
            plan.scan()
            saveGroup(state)
            savePendingJoin(nil)
            try await GroupJoin.confirm(pending)
            try await keepInKeyring()
            // The plan comes from the team cloud.
            try await syncOnce()
        }
    }

    /// Gives up on a join that is waiting.
    func cancelJoin() async {
        await step {
            guard let pending = pendingJoin else { return }
            await GroupJoin.abandon(pending)
            savePendingJoin(nil)
        }
    }

    // MARK: Syncing (SRS R11.4)

    /// Syncs with the server. Where it can't be reached, such as at a venue
    /// with no signal, the team's phones on the same Wi-Fi sync instead
    /// (SRS R13.3b).
    func syncNow() async {
        var offline = false
        await step {
            do {
                try await syncOnce()
            } catch let error as URLError where !isCertificateProblem(error) {
                // A server that answered, or a signed-out device, isn't a reason to try Wi-Fi.
                offline = true
            }
        }
        if offline {
            lastSyncChanges = nil
            syncOverWifi(offline: true)
        }
    }

    // MARK: Wi-Fi sync with the team (SRS R13), no pairing

    private let teamWifi = TeamWifiSync()

    /// What a Wi-Fi sync with the team is doing.
    var wifiStatus: TeamWifiStatus { teamWifi.status }

    /// Looks for the team's phones on this Wi-Fi for up to a minute, and
    /// syncs with each that is syncing too (SRS R13.3). The others tap Sync
    /// over Wi-Fi, or Sync Now with no signal, at about the same time.
    func syncOverWifi(offline: Bool = false) {
        guard let client = currentClient(), !client.state.removed else { return }
        teamWifi.start(client: client, plan: plan, offline: offline) { [weak self] result in
            guard let self, case .done(_, let applied, _, _, _) = result else { return }
            // A new group secret received over Wi-Fi goes into the keyring, once the server can be reached.
            await steps.run { try? await keepInKeyring() }
            if applied > 0 { lastSyncChanges = applied }
        }
    }

    func stopWifiSync() {
        teamWifi.stop()
    }

    func dismissWifiResult() {
        teamWifi.dismiss()
    }

    // MARK: The team cloud's backups (SRS R11.7f, R11.7g)

    /// One of the team cloud's daily backups, and whether this phone has the key to open it.
    struct TeamBackup: Identifiable, Equatable {
        var backup: CloudAPI.CloudBackup
        var canOpen: Bool
        var id: String { backup.id }
    }

    /// The team cloud's backups, newest first; empty with no team or none
    /// yet. Throws if the server can't be reached.
    func cloudBackups() async throws -> [TeamBackup] {
        guard let client = currentClient(), !client.state.removed, !client.state.roster.isEmpty else { return [] }
        return try await client.cloudBackups().map { TeamBackup(backup: $0, canOpen: client.canOpen($0)) }
    }

    /// True if this phone's member may restore a backup for the team: partners only (SRS R11.7f).
    var canRestoreBackups: Bool {
        guard let group, !group.removed else { return false }
        return group.role == .partner
    }

    /// Restores `backup` for the whole team (SRS R11.7f), after the user
    /// confirmed. Problems show as the team's problem.
    ///
    /// - Returns: true if it was restored.
    @discardableResult
    func restoreBackup(_ backup: CloudAPI.CloudBackup) async -> Bool {
        let ok = await step {
            guard let client = currentClient() else { throw SharingProblem("Join a wedding team first.") }
            try await client.restoreBackup(backup, plan: plan)
            try await keepInKeyring()
        }
        if ok { notice = "The plan was restored from the backup of \(backup.day) for the whole team." }
        return ok
    }

    // Says once that a partner restored the plan from a backup.
    private func noticeRestore() async {
        guard let day = await currentClient()?.takeRestoredDay() else { return }
        notice = "A partner restored the plan from the backup of \(day)."
    }

    private func syncOnce() async throws {
        guard let client = currentClient() else { return }
        let result: GroupClient.SyncResult
        do {
            result = try await client.sync(plan: plan)
        } catch is DeviceSignedOut {
            accounts.onSignedOutElsewhere()
            throw DeviceSignedOut()
        }
        lastSyncChanges = result.applied
        await noticeRestore()
        try await keepInKeyring()
    }

    /// One sync in the background, without touching the screen's problem line.
    ///
    /// - Returns: false if it failed.
    @discardableResult
    func syncInBackground() async -> Bool {
        guard group != nil else { return true }
        return await steps.run {
            do {
                _ = try await currentClient()?.sync(plan: plan)
                await noticeRestore()
                try await keepInKeyring()
                return true
            } catch is DeviceSignedOut {
                accounts.onSignedOutElsewhere()
                return false
            } catch {
                return false
            }
        }
    }

    /// A sync soon, in the background, e.g. after signing out another device.
    func syncSoon() {
        Task { await syncInBackground() }
    }

    // MARK: The account's keyring (docs/sync-protocol.md, "The keyring")

    /// Keeps the account's keyring in step with the team: adds the team, or
    /// its new group secret, and finds out whether the member left the team
    /// on another device, which leaves it here too.
    private func keepInKeyring() async throws {
        guard let client = currentClient(), let account = accounts.account else { return }
        let state = client.state
        guard let accountId = state.accountId, accountId == account.accountId, !state.removed else { return }
        let inKeyring = account.keyring.team(server: state.group.server, memberID: state.myId)
        // A partner's earlier secrets go into the keyring too (SRS R11.7g).
        let earlierDiffer = state.role == .partner && inKeyring.map {
            Set($0.earlierSecrets.map(\.epoch)) != Set(state.earlierSecrets.map(\.epoch))
        } == true
        if !state.inKeyring || inKeyring == nil || inKeyring!.epoch < state.epoch || inKeyring!.role != state.role ||
            (inKeyring!.epoch == state.epoch && earlierDiffer) {
            if state.inKeyring && inKeyring == nil {
                // Taken out of the keyring: check the server's copy before writing it back.
                let fresh = try await Accounts.refreshKeyring(account)
                accounts.saveAccount(fresh)
                if fresh.keyring.team(server: state.group.server, memberID: state.myId) == nil {
                    await leftElsewhere(client)
                    return
                }
            }
            guard let current = accounts.account else { return }
            let team = state.keyringTeam
            let updated = try await Accounts.updateKeyring(current) { $0.withTeam(team) }
            accounts.saveAccount(updated)
            if !state.inKeyring { await client.edit { $0.inKeyring = true } }
            return
        }
        // Another device may have left the team, or moved it on.
        let fresh = try await Accounts.refreshKeyring(account)
        if fresh != account { accounts.saveAccount(fresh) }
        if fresh.keyring.team(server: state.group.server, memberID: state.myId) == nil {
            await leftElsewhere(client)
        }
    }

    // The member left the team on another device: this one forgets it too ("Leaving").
    private func leftElsewhere(_ client: GroupClient) async {
        await client.edit {
            $0.removed = true
            $0.endReason = .left
        }
        clearGroup()
        invites = [:]
        notice = "You left the wedding team on another device. The plan stays on this phone."
    }

    /// After signing in: a team the account is already in comes to this
    /// device ("Signing in on a new device", SRS R12.4b). It tells the team,
    /// and loads the plan from the team cloud.
    func adoptKeyring(_ account: AccountState) async {
        await steps.run {
            guard group == nil, pendingJoin == nil,
                  let team = account.keyring.teams.first(where: { $0.server == account.server })
            else { return }
            plan.scan()
            saveGroup(GroupClient.fromKeyring(account: account, team: team))
            _ = try? await currentClient()?.sync(plan: plan)
        }
    }

    /// A device signed in before its account joined a team gets the team
    /// when the app next opens: the keyring is read again while this device
    /// has no team (SRS R12.4b).
    private func checkKeyring() async {
        guard let account = accounts.account, group == nil, pendingJoin == nil else { return }
        let fresh: AccountState
        do {
            fresh = try await Accounts.refreshKeyring(account)
        } catch let error as ServerError where error.isUnauthorized {
            accounts.onSignedOutElsewhere()
            return
        } catch {
            return // Offline, or unreadable: tried again next time.
        }
        if fresh != account { accounts.saveAccount(fresh) }
        await adoptKeyring(fresh)
    }

    /// Signed out or deleted: forget the account's team on this device; the plan stays.
    func forgetAccountTeam() async {
        guard let group, group.accountId != nil else { return }
        clearGroup()
        invites = [:]
    }

    /// Removes a member from the team, with a new group secret (SRS R11.6f). Partners only.
    func removeMember(_ memberId: String) async {
        await step { try await currentClient()?.removeMember(memberId, plan: plan) }
    }

    /// Leaves the team ("Leaving"), or, once this phone was removed, tidies
    /// up: the server forgets this phone's inbox, and this phone forgets the
    /// team's keys. The plan itself stays on the phone.
    @discardableResult
    func leaveGroup() async -> Bool {
        await step {
            guard let client = currentClient() else { return }
            try await client.leave(plan: plan)
            let state = client.state
            // Leaving on one device leaves on all of them: the team leaves the keyring.
            if let account = accounts.account, state.accountId == account.accountId, state.endReason != .signedOut {
                if let updated = try? await Accounts.updateKeyring(account, change: {
                    $0.withoutTeam(server: state.group.server, memberID: state.myId)
                }) {
                    accounts.saveAccount(updated)
                }
            }
            clearGroup()
            invites = [:]
        }
    }

    // MARK: While a team screen is open

    /// While a screen that watches the team is open (Wedding team, or the
    /// setup's invite step), checks every few seconds for a join request
    /// (inviter) or an answer (joiner), so the code shows promptly, and
    /// syncs about once a minute.
    ///
    /// Screens are counted, because one can appear before another disappears.
    func onTeamScreen(shown: Bool) {
        screensWatching = shown ? screensWatching + 1 : max(screensWatching - 1, 0)
        watching?.cancel()
        watching = nil
        guard screensWatching > 0 else { return }
        watching = Task {
            await checkKeyring()
            var round = 0
            while !Task.isCancelled {
                let waitingForAnswer = pendingJoin != nil
                let hasInvites = group?.myInvites.isEmpty == false
                if !isBusy && (waitingForAnswer || hasInvites) {
                    await step(quiet: true) {
                        if waitingForAnswer {
                            try await pollJoin()
                        } else {
                            try await checkInvites()
                        }
                    }
                }
                // Changes from the others, about once a minute while looking.
                round += 1
                if round % 12 == 0 && !isBusy && group != nil {
                    await step(quiet: true) { try await syncOnce() }
                }
                try? await Task.sleep(for: .seconds(Self.pollSeconds))
            }
        }
    }

    /// The app came on screen: sync, unless it did within the last minute
    /// (switching apps back and forth). Away from the wedding day, this is
    /// when the plan syncs.
    func onAppVisible() async {
        // Sign-ins waiting for this account's approval show when the app opens (SRS R12.5).
        await accounts.checkApprovals()
        await checkKeyring()
        BackgroundWork.scheduleNext()
        guard let group, !group.removed else { return }
        if currentMillis() - group.lastSyncAt > Self.visibleSyncAfterMillis {
            await syncInBackground()
        }
    }

    // MARK: Background syncs, on the wedding day only

    /// The wedding day while in a team, or nil: when to sync in the background.
    var backgroundSyncDay: Date? {
        guard inTeam else { return nil }
        return DayText.date(from: UserDefaults.standard.string(forKey: StorageKeys.weddingDate) ?? "")
    }

    /// True if today is the wedding day and this phone is in a team.
    func isWeddingDay(now: Date = .now) -> Bool {
        guard let day = backgroundSyncDay else { return false }
        return Calendar.current.isDate(day, inSameDayAs: now)
    }

    // MARK: Words for the user

    private func describe(_ error: Error) -> String {
        switch error {
        case let problem as SharingProblem:
            return problem.message
        case let error as InviteNotAllowed:
            switch error.reason {
            case .roleFull:
                return "That role is full: a wedding team has two partners and one coordinator, counting open invites."
            case .notAllowed:
                return "Only the couple can invite people to this role."
            case .notYetSupported:
                return "That comes in a later update of Rockgel."
            }
        case let error as GroupProtocolError where error == .unknownFormat:
            return "Update Rockgel to keep syncing."
        case is DeviceSignedOut:
            return "This phone was signed out of your account. The plan stays on this phone."
        case let error as CloudRestoreError:
            switch error.reason {
            case .noKey:
                return "This phone no longer has the key for that backup. It's from before someone left the team."
            case .unreadable:
                return "That backup couldn't be read or checked, so the plan wasn't changed."
            }
        case is GroupMailboxGone:
            return "The team is no longer on the server."
        case let error as ServerError:
            if error.isTooManyRequests { return "The server is busy. Try again in a minute." }
            if error.isGone { return Self.goneInvite }
            switch error.status {
            case 507: return "The server is full. Try again later."
            case 500...: return "The server had a problem. Try again later."
            default: return "The server refused that (error \(error.status))."
            }
        case is URLError:
            return "Couldn't reach the server. Check your internet connection."
        case is GroupProtocolError:
            return "Something sent from another phone couldn't be read."
        default:
            return "Something went wrong: \(error.localizedDescription)"
        }
    }

    private func roleWord(_ role: Role) -> String {
        switch role {
        case .partner: "partner"
        case .coordinator: "Day-of Coordinator"
        case .viewer: "viewer"
        case .vendor: "vendor"
        }
    }
}
