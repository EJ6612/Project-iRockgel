//
//  TeamManager.swift
//  Project iRockgel
//

import Foundation
import Observation
import SwiftData

/// This phone's wedding team (SRS R11, R12): starting one, inviting and
/// approving, joining, syncing and leaving. One per app.
///
/// The app contacts the team's server only when the user does something on
/// the Sharing screen, while it's open (about once a minute, SRS R11.4b),
/// when the app comes on screen, and soon after the plan changes here.
@MainActor
@Observable
final class TeamManager {
    static let shared = TeamManager()

    /// This phone's team, or nil.
    private(set) var state: GroupState?
    /// A join waiting for the inviter's answer.
    private(set) var pendingJoin: PendingJoin?
    /// Where each of this phone's invites is up to, by invite id.
    private(set) var inviteProgress: [String: GroupClient.InviteProgress] = [:]
    private(set) var working: String?
    private(set) var problem: String?
    private(set) var notice: String?
    /// How many items the last sync changed here.
    private(set) var lastSyncChanges: Int?

    var isBusy: Bool { working != nil }

    private let plan: PlanSync
    private let accounts: AccountManager
    private var client: GroupClient?
    private var watching: Task<Void, Never>?
    private var screensWatching = 0
    private var syncSoon: Task<Void, Never>?
    private var saveObserver: NSObjectProtocol?
    private var stepRunning = false
    /// Wi-Fi sync with the team's phones nearby (SRS R13).
    let wifi: TeamWifiSync

    private init() {
        plan = PlanSync.shared
        accounts = AccountManager.shared
        wifi = TeamWifiSync(plan: PlanSync.shared) { TeamManager.shared.currentClient() }
        state = GroupStore.group()
        pendingJoin = GroupStore.pendingJoin()
        if var kept = state, !plan.hadRecord {
            // The app was deleted and installed again: the Keychain kept the
            // team, but the plan and its change numbers start over. Send this
            // phone's changes from the start, and load the plan from the team cloud.
            kept.sentUpToSeq = 0
            kept.weddingDateSent = 0
            kept.cloudToLoad = true
            kept.lastSeen = nil
            GroupStore.save(kept)
            state = kept
        }
        publishRole()
        // The plan's changes are recorded as it's saved, while in a team.
        saveObserver = NotificationCenter.default.addObserver(
            forName: ModelContext.didSave, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.planSaved() }
        }
    }

    private static var logFolder: URL? {
        try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                     appropriateFor: nil, create: true).appending(path: "team-log")
    }

    private func currentClient() -> GroupClient? {
        guard let state else { return nil }
        if let client, client.state.myId == state.myId, client.state.group == state.group { return client }
        let made = GroupClient(state, log: EnvelopeLog(folder: Self.logFolder)) { [weak self] next in
            // A client of a team this phone has since left or replaced changes nothing.
            guard let self, let current = self.state, current.myId == next.myId, current.group == next.group
            else { return }
            GroupStore.save(next)
            self.state = next
            self.publishRole()
        }
        client = made
        return made
    }

    /// The role sets whether the plan can be changed on this phone (SRS R11.1d).
    private func publishRole() {
        let defaults = UserDefaults.standard
        if let state, !state.removed {
            if defaults.string(forKey: TeamKeys.role) != state.role.rawValue {
                defaults.set(state.role.rawValue, forKey: TeamKeys.role)
            }
        } else if defaults.string(forKey: TeamKeys.role) != nil {
            defaults.removeObject(forKey: TeamKeys.role)
        }
    }

    func dismissMessages() {
        problem = nil
        notice = nil
    }

    /// Runs `work` as one step, turning a failure into a problem. Steps run
    /// one at a time: a quiet one is skipped while another runs, and one the
    /// user asked for waits its turn, so a tap is never lost.
    ///
    /// - Parameter quiet: a check the screen makes by itself: not shown as
    ///   busy, and a dropped connection isn't reported.
    @discardableResult
    private func step(_ label: String?, quiet: Bool = false, _ work: () async throws -> Void) async -> Bool {
        if quiet {
            guard !stepRunning else { return false }
        } else {
            if stepRunning { working = label }
            while stepRunning {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        stepRunning = true
        if !quiet {
            working = label
            problem = nil
        }
        defer {
            stepRunning = false
            if !quiet { working = nil }
        }
        do {
            try await work()
            return true
        } catch is CancellationError {
            return false
        } catch is DeviceSignedOut {
            accounts.signedOutElsewhere()
            return false
        } catch {
            if !quiet || error is Problem { problem = Self.describe(error) }
            return false
        }
    }

    private func launch(_ label: String, _ work: @escaping () async throws -> Void) {
        Task { await step(label, work) }
    }

    // MARK: Starting a team (SRS R11.1a)

    /// Starts a server-first team on the account's server, with this phone's
    /// member as its first partner (SRS R12.1a: partners have accounts).
    func createTeam() {
        launch("Starting your wedding team…") {
            guard self.state == nil else { return }
            guard let account = self.accounts.account else { throw Problem("Sign in or create an account first.") }
            // A team made after its sync would have ended would end at its first sync (SRS R11.4f).
            if SyncEnd.hasEnded(wedding: self.plan.weddingDateText, extended: false, now: .now) {
                throw Problem("Your wedding was more than 15 days ago, and online sync stops 15 days after it, so a new team would stop at once. Share a backup file instead.")
            }
            _ = try await RockgelServer.check(typed: account.server)
            self.plan.scan()
            let state = try await GroupClient.createServerGroup(account: account, name: self.plan.myName,
                                                                sentUpToSeq: self.plan.latestSeq)
            self.adopt(state)
            try await self.syncOnce()
        }
    }

    private func adopt(_ state: GroupState) {
        wifi.stop()
        EnvelopeLog(folder: Self.logFolder).clear()
        client = nil
        GroupStore.save(state)
        self.state = state
        inviteProgress = [:]
        publishRole()
        updateSyncEndReminders()
        // Partners and the coordinator get the sync-end reminders (SRS R11.4f).
        if state.role == .partner || state.role == .coordinator {
            Task { await NotificationAccess.requestIfUndecided() }
        }
    }

    // MARK: Inviting (SRS R11.2)

    func createInvite(role: TeamRole) {
        launch("Making the invite…") {
            _ = try await self.currentClient()?.createInvite(role: role)
            try await self.checkInvites()
        }
    }

    /// The link to share for one of this phone's invites.
    func inviteLink(_ invite: MyInvite) -> String? {
        guard let state else { return nil }
        return InviteLink(server: state.group.server, role: invite.role, secret: invite.inviteSecret).link
    }

    func roleIsFull(_ role: TeamRole) -> Bool {
        currentClient()?.roleIsFull(role, vendorID: nil) ?? true
    }

    private func checkInvites() async throws {
        guard let client = currentClient() else { return }
        var progress: [String: GroupClient.InviteProgress] = [:]
        for invite in client.state.myInvites {
            let answer = try await client.checkInvite(invite.id)
            if answer != .gone { progress[invite.id] = answer }
        }
        inviteProgress = progress
    }

    /// Approves the join request on an invite once the user compared the code (SRS R11.2d).
    func approve(_ inviteID: String) {
        launch("Approving…") {
            try await self.currentClient()?.approveInvite(inviteID, plan: self.plan)
            try await self.checkInvites()
        }
    }

    func decline(_ inviteID: String) {
        launch("Declining…") {
            try await self.currentClient()?.declineInvite(inviteID)
            try await self.checkInvites()
        }
    }

    func cancelInvite(_ inviteID: String) {
        launch("Cancelling the invite…") {
            try await self.currentClient()?.cancelInvite(inviteID)
            try await self.checkInvites()
        }
    }

    // MARK: Joining (SRS R11.2c, R11.2e)

    /// Reads an invite, to show its server and role before asking to join.
    func parse(_ text: String) -> InviteLink? { InviteLink.parse(text) }

    /// Asks to join with a pasted or scanned invite, as `name`.
    func startJoin(_ link: InviteLink, name: String) {
        launch("Asking to join…") {
            guard self.state == nil else { throw Problem("This phone is already in a wedding team.") }
            guard self.pendingJoin == nil else { return }
            guard let server = link.server else {
                throw Problem("Joining a Wi-Fi-only team comes in a later update of \(AppInfo.name).")
            }
            // Partners and the coordinator join with an account (SRS R12.1a); viewers without.
            var account: AccountState?
            if link.needsAccount {
                guard let signedIn = self.accounts.account else {
                    throw Problem("This invite is for a \(link.role.label.lowercased()): sign in or create an account first, on \(RockgelServer.host(of: server)).")
                }
                guard signedIn.server == server else {
                    // An account stays on its server, and a team is on one server (SRS R11.11d).
                    throw Problem("This invite is for a team on \(RockgelServer.host(of: server)), but your account is on \(RockgelServer.host(of: signedIn.server)). Sign out, then sign in or create an account on \(RockgelServer.host(of: server)).")
                }
                // The copy here may be out of date: the team may have been joined on another device.
                let fresh = try await Accounts.refreshKeyring(signedIn)
                self.accounts.update(fresh)
                if !fresh.keyring.teams.isEmpty {
                    Task { await self.adoptKeyring(fresh) }
                    throw Problem("Your account is already in a wedding team, so it's being added to this phone.")
                }
                account = fresh
            }
            let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let pending: PendingJoin
            do {
                pending = try await GroupJoin.start(link: link, name: typed.isEmpty ? self.plan.myName : typed,
                                                    deviceID: DeviceIdentity.id(), account: account)
            } catch let error as GroupAPI.ServerError where error.status == 410 {
                throw Problem(Self.goneInvite)
            }
            GroupStore.save(pending)
            self.pendingJoin = pending
        }
    }

    private func pollJoin() async throws {
        guard let pending = pendingJoin else { return }
        switch try await GroupJoin.poll(pending) {
        case .waiting:
            return
        case .gone:
            await GroupJoin.abandon(pending)
            GroupStore.save(Optional<PendingJoin>.none)
            pendingJoin = nil
            throw Problem(Self.goneInvite)
        case .approved(let state):
            // The team's plan and wedding date win over this phone's (SRS R11.4e).
            plan.prepareForJoining()
            adopt(state)
            GroupStore.save(Optional<PendingJoin>.none)
            pendingJoin = nil
            try await GroupJoin.confirm(pending)
            try await syncOnce()
        }
    }

    func checkJoin() {
        launch("Checking…") { try await self.pollJoin() }
    }

    func cancelJoin() {
        launch("Cancelling…") {
            guard let pending = self.pendingJoin else { return }
            await GroupJoin.abandon(pending)
            GroupStore.save(Optional<PendingJoin>.none)
            self.pendingJoin = nil
        }
    }

    // MARK: Syncing (SRS R11.4)

    func syncNow() {
        launch("Syncing…") {
            do {
                try await self.syncOnce()
            } catch is GroupAPI.ConnectionError {
                // Sync Now syncs over Wi-Fi when the server can't be reached (SRS R13.3b).
                self.syncOverWifi(offline: true)
            }
        }
    }

    /// Looks for the team's phones on this Wi-Fi for a minute and syncs with
    /// each one also syncing (SRS R13.3). `offline`: Sync Now couldn't reach the server.
    func syncOverWifi(offline: Bool = false) {
        guard let state, !state.removed else { return }
        problem = nil
        notice = nil
        wifi.start(offline: offline) { [weak self] result in
            guard let self, case .done(_, let applied, _, let movedEpoch, _) = result else { return }
            if applied > 0 { lastSyncChanges = applied }
            // A new group secret that came over Wi-Fi goes to the keyring at the next online sync.
            if movedEpoch { updateSyncEndReminders() }
        }
    }

    private func syncOnce() async throws {
        guard let client = currentClient() else { return }
        let wasOn = !client.state.removed
        let result = try await client.sync(plan: plan)
        if wasOn && client.state.endReason == .syncEnded { return await syncEnded(client.state) }
        updateSyncEndReminders()
        lastSyncChanges = result.applied
        if let day = state?.restoredDay {
            notice = "A partner restored the plan from the backup of \(Self.dayText(day))."
            await client.edit { $0.restoredDay = nil }
        }
        try await keepInKeyring()
    }

    /// The plan was saved: record what changed, and send it soon.
    private func planSaved() {
        guard let state, !state.removed, state.role.canEdit else { return }
        syncSoon?.cancel()
        syncSoon = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            plan.scan()
            await step(nil, quiet: true) { try await self.syncOnce() }
        }
    }

    /// The app came on screen: sync, unless it did in the last minute.
    func onAppVisible() {
        checkKeyring()
        guard let state, !state.removed else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if now - state.lastSyncAt > 60_000 {
            Task { await step(nil, quiet: true) { try await self.syncOnce() } }
        }
    }

    /// While the Sharing screen is open: every few seconds, checks for a
    /// join request or an answer, so the code shows promptly, and syncs
    /// about once a minute (SRS R11.4b).
    func screenShown(_ shown: Bool) {
        screensWatching = max(0, screensWatching + (shown ? 1 : -1))
        watching?.cancel()
        watching = nil
        guard screensWatching > 0 else { return }
        checkKeyring()
        watching = Task {
            var round = 0
            while !Task.isCancelled {
                if pendingJoin != nil {
                    await step(nil, quiet: true) { try await self.pollJoin() }
                } else if state?.myInvites.isEmpty == false {
                    await step(nil, quiet: true) { try await self.checkInvites() }
                }
                if round % 12 == 0, let state, !state.removed {
                    await step(nil, quiet: true) { try await self.syncOnce() }
                }
                round += 1
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    // MARK: Leaving (SRS R11.1f)

    /// Leaves the team, or once this phone was removed, forgets it. The plan stays.
    func leave() {
        launch("Leaving the team…") {
            guard let client = self.currentClient() else { return }
            try await client.leave(plan: self.plan)
            let state = client.state
            // Leaving on one device leaves on all of them: the team leaves the keyring.
            if let account = self.accounts.account, state.accountId == account.accountID,
               state.endReason != .signedOut {
                if let updated = try? await Accounts.updateKeyring(account, change: { keyring in
                    keyring.without(server: state.group.server, memberID: state.myId)
                }) {
                    self.accounts.update(updated)
                }
            }
            self.forgetTeamHere()
        }
    }

    private func forgetTeamHere() {
        EnvelopeLog(folder: Self.logFolder).clear()
        GroupStore.save(Optional<GroupState>.none)
        wifi.stop()
        client = nil
        state = nil
        SyncEndReminders.update(for: nil, wedding: nil)
        inviteProgress = [:]
        lastSyncChanges = nil
        publishRole()
    }

    // MARK: Sync ends after the wedding (SRS R11.4f)

    /// When syncing stops: the end of the day returned. Nil with no wedding
    /// date, or for a team that doesn't end.
    var syncLastDay: Date? {
        guard let state, !state.removed, state.group.server != nil, let wedding = plan.weddingDateText else { return nil }
        return SyncEnd.lastDay(wedding: wedding, extended: state.syncExtended ?? false)
    }

    /// A partner keeps syncing on for 30 more days, from the Sharing screen
    /// or the reminder.
    func extendSync() {
        launch("Keeping sync on…") {
            guard let client = self.currentClient() else { return }
            try await client.extendSync(plan: self.plan)
            self.updateSyncEndReminders()
            if let last = self.syncLastDay {
                self.notice = "Syncing now stops at the end of \(last.formatted(date: .long, time: .omitted))."
            }
        }
    }

    private func updateSyncEndReminders() {
        SyncEndReminders.update(for: state, wedding: plan.weddingDateText)
    }

    // Online sync stopped: the team leaves the keyring, so a phone signing in later doesn't look for it.
    private func syncEnded(_ state: GroupState) async {
        // Wi-Fi sync stops with online sync (SRS R13.4e).
        wifi.stop()
        updateSyncEndReminders()
        if let account = accounts.account, state.accountId == account.accountID,
           let updated = try? await Accounts.updateKeyring(account, change: { keyring in
               keyring.without(server: state.group.server, memberID: state.myId)
           }) {
            accounts.update(updated)
        }
        // The Sharing screen's ended section says why (SRS R11.1g).
    }

    // MARK: Removing (SRS R11.6f)

    /// A partner removes a member: the team moves to a new secret and
    /// mailbox without them.
    func removeMember(_ memberID: String) {
        launch("Removing…") {
            guard let client = self.currentClient() else { return }
            let name = client.state.member(memberID)?.name ?? ""
            try await client.removeMember(memberID, plan: self.plan)
            try await self.keepInKeyring()
            self.notice = name.isEmpty ? "Removed from the team." : "\(name) was removed from the team."
        }
    }

    // MARK: Team cloud backups (SRS R11.7f)

    /// The team cloud's daily backups, for a partner to restore one.
    func cloudBackups() async throws -> [GroupAPI.CloudBackup] {
        guard let client = currentClient() else { return [] }
        return try await client.cloudBackups()
    }

    /// A backup's day, such as "2026-12-17", as a date to read.
    static func dayText(_ day: String?) -> String {
        guard let day else { return "an unknown day" }
        return DayText.date(from: day)?.formatted(date: .abbreviated, time: .omitted) ?? day
    }

    func canOpen(_ backup: GroupAPI.CloudBackup) -> Bool { currentClient()?.canOpen(backup) ?? false }

    /// Replaces the whole team's plan with a backup, after the partner confirmed.
    func restoreBackup(_ backup: GroupAPI.CloudBackup, done: @escaping () -> Void = {}) {
        launch("Restoring the backup…") {
            guard let client = self.currentClient() else { return }
            try await client.restoreBackup(backup, plan: self.plan)
            self.notice = "The team's plan was restored from the backup of \(Self.dayText(backup.day))."
            done()
        }
    }

    // MARK: The account's keyring ("The keyring")

    /// Keeps the account's keyring in step with the team, and finds out
    /// whether the member left the team on another device.
    private func keepInKeyring() async throws {
        guard let client = currentClient(), let account = accounts.account else { return }
        let state = client.state
        guard state.accountId == account.accountID, !state.removed else { return }
        let stored = account.keyring.team(server: state.group.server, memberID: state.myId)
        let earlierChanged = state.role == .partner
            && (stored?.earlierSecrets ?? []) != (state.earlierSecrets ?? [])
        if !state.inKeyring || stored == nil || stored!.epoch < state.epoch || stored!.role != state.role
            || earlierChanged {
            if state.inKeyring && stored == nil {
                // Taken out of the keyring: check the server's copy before writing it back.
                let fresh = try await Accounts.refreshKeyring(account)
                accounts.update(fresh)
                if fresh.keyring.team(server: state.group.server, memberID: state.myId) == nil {
                    return leftElsewhere()
                }
            }
            let team = state.keyringTeam
            let updated = try await Accounts.updateKeyring(accounts.account ?? account) { $0.with(team) }
            accounts.update(updated)
            if !state.inKeyring { await client.edit { $0.inKeyring = true } }
            return
        }
        // Another device may have left the team.
        let fresh = try await Accounts.refreshKeyring(account)
        if fresh != account { accounts.update(fresh) }
        if fresh.keyring.team(server: state.group.server, memberID: state.myId) == nil { leftElsewhere() }
    }

    private func leftElsewhere() {
        forgetTeamHere()
        notice = "You left the wedding team on another device. The plan stays on this phone."
    }

    /// After signing in: a team the account is already in comes to this
    /// phone (SRS R12.4b). It tells the team, and the plan follows from the team cloud.
    func adoptKeyring(_ account: AccountState) async {
        guard state == nil, pendingJoin == nil,
              let team = account.keyring.firstTeam(server: account.server),
              let made = try? GroupClient.fromKeyring(account: account, team: team)
        else { return }
        plan.prepareForJoining()
        adopt(made)
        await step(nil, quiet: true) { try await self.syncOnce() }
    }

    /// A phone signed in before its account joined a team gets the team
    /// when the app next opens (SRS R12.4b).
    private func checkKeyring() {
        guard let account = accounts.account, state == nil, pendingJoin == nil else { return }
        Task {
            guard let fresh = try? await Accounts.refreshKeyring(account) else { return }
            if fresh != account { accounts.update(fresh) }
            await adoptKeyring(fresh)
        }
    }

    /// Signed out or deleted: forget the account's team on this phone; the plan stays.
    func forgetAccountTeam() {
        guard let state, state.accountId != nil else { return }
        forgetTeamHere()
    }

    // MARK: Messages

    private struct Problem: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private static let goneInvite = "That invite was used, cancelled, declined or has run out. Ask for a new one."

    static func describe(_ error: Error) -> String {
        switch error {
        case let problem as Problem:
            return problem.message
        case let problem as RockgelServer.CheckProblem:
            return problem.message
        case let notAllowed as InviteNotAllowed:
            switch notAllowed.reason {
            case .notAllowed: return "Only partners can invite people to the team."
            case .roleFull: return "That role is full, counting invites that are still open."
            case .notYetSupported: return "Inviting vendors comes in a later update of \(AppInfo.name)."
            }
        case let error as GroupAPI.ServerError where error.status == 410:
            return goneInvite
        case let problem as CloudRestoreProblem:
            switch problem {
            case .noKey: return "This phone no longer has the key for that backup."
            case .unreadable: return "That backup can't be opened or checked, so nothing changed."
            }
        case is GroupJoin.Problem:
            return "That invite can't be used from this phone."
        default:
            return AccountManager.describe(error)
        }
    }
}
