//
//  AccountManager.swift
//  Project iRockgel
//

import Foundation
import Observation
import UIKit

/// The account on this phone (SRS R12): creating one, signing in and out,
/// approvals, devices, the password and recovery code, and deleting it. One
/// per app, shared through the environment.
///
/// The password never leaves the phone and isn't kept: each step that needs
/// it asks for it again. The app contacts the server only when the user
/// does something here, or opens the Account screen while signed in (R14).
@MainActor
@Observable
final class AccountManager {
    static let shared = AccountManager()

    /// The signed-in account, or nil.
    private(set) var account: AccountState?

    /// What is under way, in words, e.g. "Checking your password…".
    private(set) var working: String?
    private(set) var problem: String?
    /// Something to tell the user that isn't a problem, e.g. "You're signed out."
    private(set) var notice: String?
    /// The account as the server describes it.
    private(set) var info: AccountAPI.Account?
    /// Sign-ins waiting for this account's approval (R12.5).
    private(set) var approvals: [AccountAPI.Approval] = []
    /// The code to show while this phone waits for approval.
    private(set) var waitingCode: String?
    /// A new recovery code to show once, until the user says it's saved (R12.3c).
    private(set) var recoveryCode: String?
    /// Signed in with the recovery code: ask for a new password.
    private(set) var needsNewPassword = false
    /// The user chose "Later" when asked for the new password.
    var newPasswordPutOff = false
    /// The server's description, for the policy links and the portal (R14.5, R12.8).
    var serverInfo: RockgelServer.Info? {
        loadedInfo?.server == server ? loadedInfo?.info : nil
    }
    private var loadedInfo: (server: String, info: RockgelServer.Info)?

    var isBusy: Bool { working != nil }

    /// True while the Account screen is open, where waiting approvals are
    /// listed, so they aren't also asked about over it.
    var isShowingAccountScreen = false

    private var pendingSignIn: Accounts.PendingSignIn?
    private var waiting: Task<Void, Never>?
    // Only while asking for a new password after signing in with it.
    private var usedRecoveryCode: String?

    private init() {
        account = AccountStore.read()
    }

    /// The server everything uses: the account's, or the one chosen on the
    /// Sharing screen while signed out (SRS R11.11).
    var server: String { account?.server ?? RockgelServer.current() }

    /// A suggested name for this phone, e.g. "iPhone".
    var defaultDeviceName: String {
        let name = NewDevice.cleanName(UIDevice.current.name)
        return name.isEmpty ? NewDevice.cleanName(UIDevice.current.model) : name
    }

    var portalAddress: String { RockgelServer.portal(of: server, info: serverInfo) }

    func dismissMessages() {
        problem = nil
        notice = nil
    }

    // MARK: Steps

    /// Runs `work` as one step, showing `working` and turning a failure into a problem.
    private func step(_ working: String, _ work: @escaping @MainActor () async throws -> Void) {
        guard !isBusy else { return }
        self.working = working
        problem = nil
        notice = nil
        Task {
            defer { self.working = nil }
            do {
                try await work()
            } catch is CancellationError {
            } catch {
                problem = Self.describe(error)
            }
        }
    }

    /// Fetches the server's description, for the consent text's links and the portal.
    func loadServerInfo() {
        let server = server
        Task {
            guard let info = try? await RockgelServer.check(typed: server).info else { return }
            loadedInfo = (server, info)
        }
    }

    private func checkServer(_ server: String) async throws {
        do {
            loadedInfo = (server, try await RockgelServer.check(typed: server).info)
        } catch let problem as RockgelServer.CheckProblem {
            throw Problem(problem.message)
        }
    }

    private func newDevice(_ name: String) -> NewDevice {
        let cleaned = NewDevice.cleanName(name)
        return NewDevice(id: DeviceIdentity.id(), name: cleaned.isEmpty ? defaultDeviceName : cleaned)
    }

    // MARK: Creating an account and signing in (R12.2–R12.5)

    /// Creates an account, after the user agreed to the server's privacy
    /// policy and terms of use. The recovery code is then shown once.
    func createAccount(username: String, password: String, deviceName: String) {
        let server = server
        step("Creating your account… This takes a few seconds.") {
            try await self.checkServer(server)
            let code = BackupCrypto.generateRecoveryCode()
            let account = try await Accounts.create(
                server: server, username: username.trimmingCharacters(in: .whitespaces), password: password,
                recoveryCode: code, device: self.newDevice(deviceName)
            )
            self.recoveryCode = code
            self.signedIn(account)
            // The account is made: a failure to load its details isn't a problem now.
            try? await self.refreshNow()
        }
    }

    /// The user has written down the new recovery code.
    func recoveryCodeSaved() {
        recoveryCode = nil
    }

    /// Signs in with the password, or the recovery code if `recovery`. With
    /// the account's approval setting on, this phone then shows a code and
    /// waits for a signed-in device to approve (R12.5).
    func signIn(username: String, secret: String, recovery: Bool, deviceName: String) {
        let server = server
        step("Checking your password…") {
            try await self.checkServer(server)
            let progress = try await Accounts.signIn(
                server: server, username: username.trimmingCharacters(in: .whitespaces), secret: secret,
                recovery: recovery, device: self.newDevice(deviceName)
            )
            switch progress {
            case let .done(account):
                if recovery {
                    self.usedRecoveryCode = secret
                    self.needsNewPassword = true
                    self.newPasswordPutOff = false
                }
                self.signedIn(account)
                try? await self.refreshNow()
            case let .needsApproval(pending):
                self.pendingSignIn = pending
                self.waitingCode = pending.code
                self.waitForApproval()
            }
        }
    }

    private func waitForApproval() {
        waiting?.cancel()
        waiting = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard let pending = pendingSignIn, !Task.isCancelled else { return }
                let done: AccountState?
                do {
                    done = try await Accounts.poll(pending)
                } catch let error as AccountAPI.ServerError where error.status == 410 {
                    pendingSignIn = nil
                    waitingCode = nil
                    problem = "The sign-in wasn't approved in time, or was declined. Try again."
                    return
                } catch {
                    continue // Tried again in a moment.
                }
                guard let done else { continue }
                if Task.isCancelled || pendingSignIn == nil {
                    // Cancelled while it was being approved: don't leave the
                    // new device signed in on the server.
                    try? await AccountAPI(server: done.server).signOut(key: done.key)
                    return
                }
                pendingSignIn = nil
                waitingCode = nil
                signedIn(done)
                try? await refreshNow()
                return
            }
        }
    }

    /// Stops waiting for approval.
    func cancelSignIn() {
        waiting?.cancel()
        waiting = nil
        pendingSignIn = nil
        waitingCode = nil
    }

    /// Sets a new password after signing in with the recovery code.
    func setNewPassword(_ newPassword: String) {
        guard let account, let code = usedRecoveryCode else { return }
        step("Saving your new password…") {
            try await Accounts.changePassword(account, proof: code, recovery: true, newPassword: newPassword)
            self.usedRecoveryCode = nil
            self.needsNewPassword = false
            self.newPasswordPutOff = false
            self.notice = "Your password was changed."
        }
    }

    private func signedIn(_ account: AccountState) {
        AccountStore.save(account)
        self.account = account
        // A team the account is already in comes to this phone (SRS R12.4b).
        Task { await TeamManager.shared.adoptKeyring(account) }
    }

    /// Saves a newer copy of the account, e.g. with its keyring updated by the team.
    func update(_ account: AccountState) {
        guard self.account?.accountID == account.accountID, self.account != account else { return }
        AccountStore.save(account)
        self.account = account
    }

    /// The server no longer knows this phone's key: it was signed out elsewhere (SRS R12.4e).
    func signedOutElsewhere() {
        forget("This phone was signed out of your account. The plan stays on this phone.")
    }

    // MARK: The account (R12.4–R12.6)

    /// Reloads the account's devices, sign-ins and waiting approvals.
    func refresh() {
        guard account != nil else { return }
        step("Loading your account…") { try await self.refreshNow() }
    }

    /// Checks quietly for sign-ins waiting for approval, e.g. when the app
    /// comes on screen (R12.5).
    func checkApprovals() {
        guard let account, !isBusy else { return }
        Task {
            do {
                approvals = try await AccountAPI(server: account.server).approvals(key: account.key)
            } catch let error as AccountAPI.ServerError where error.isUnauthorized {
                forget("This phone was signed out of your account. The plan stays on this phone.")
            } catch {}
        }
    }

    private func refreshNow() async throws {
        guard let account else { return }
        let api = AccountAPI(server: account.server)
        do {
            let info = try await api.account(key: account.key)
            let approvals = try await api.approvals(key: account.key)
            self.info = info
            self.approvals = approvals
        } catch let error as AccountAPI.ServerError where error.isUnauthorized {
            forget("This phone was signed out of your account. The plan stays on this phone.")
        }
    }

    /// Approves or declines a sign-in, once the user compared the code (R12.5).
    func answerApproval(id: String, approve: Bool) {
        guard let account else { return }
        step(approve ? "Approving…" : "Declining…") {
            do {
                try await AccountAPI(server: account.server).answerApproval(key: account.key, id: id, approve: approve)
            } catch let error as AccountAPI.ServerError where error.status == 410 {
                // Already answered, or expired.
            }
            try await self.refreshNow()
        }
    }

    func renameDevice(_ name: String) {
        guard var account else { return }
        let trimmed = NewDevice.cleanName(name)
        guard !trimmed.isEmpty else { return }
        step("Renaming…") {
            try await AccountAPI(server: account.server).renameDevice(key: account.key, name: trimmed)
            account.deviceName = trimmed
            self.signedIn(account)
            try await self.refreshNow()
        }
    }

    /// Signs out another of the account's devices, proven by the password (R12.4e).
    func signOutDevice(id: String, password: String) {
        guard let account else { return }
        step("Signing that device out…") {
            let loginKey = await Accounts.loginKey(account, password: password)
            try await AccountAPI(server: account.server)
                .signOutDevice(key: account.key, deviceID: id, currentLoginKey: loginKey)
            try await self.refreshNow()
        }
    }

    /// Turns the approval setting on or off; off needs the password (R12.5).
    func setRequireApproval(_ on: Bool, password: String?) {
        guard let account else { return }
        step("Saving…") {
            var loginKey: Data?
            if !on, let password {
                loginKey = await Accounts.loginKey(account, password: password)
            }
            try await AccountAPI(server: account.server)
                .setRequireApproval(key: account.key, on: on, currentLoginKey: loginKey)
            try await self.refreshNow()
        }
    }

    /// Changes the password, proven by the current one (R12.6). Other devices stay signed in.
    func changePassword(current: String, new: String) {
        guard let account else { return }
        step("Changing your password… This takes a few seconds.") {
            try await Accounts.changePassword(account, proof: current, recovery: false, newPassword: new)
            self.notice = "Your password was changed."
        }
    }

    /// Makes a new recovery code, proven by the password; the old one stops working.
    func newRecoveryCode(password: String) {
        guard let account else { return }
        step("Making a new recovery code…") {
            let code = BackupCrypto.generateRecoveryCode()
            try await Accounts.changeRecoveryCode(account, password: password, newCode: code)
            self.recoveryCode = code
        }
    }

    /// Signs this phone out (R12.4e): its keys for the account are deleted;
    /// the plan stays on it.
    func signOut() {
        guard let account else { return }
        step("Signing out…") {
            do {
                try await AccountAPI(server: account.server).signOut(key: account.key)
            } catch let error as AccountAPI.ServerError where error.isUnauthorized {
                // Already signed out on the server.
            }
            self.forget("You're signed out. The plan stays on this phone.")
        }
    }

    /// Deletes the account at once (R12.7). Nothing changes on the phone
    /// until the server has accepted the password.
    func deleteAccount(password: String) {
        guard let account else { return }
        step("Deleting your account…") {
            let loginKey = await Accounts.loginKey(account, password: password)
            try await AccountAPI(server: account.server).deleteAccount(key: account.key, currentLoginKey: loginKey)
            self.forget("Your account was deleted. The plan stays on this phone.")
        }
    }

    private func forget(_ notice: String) {
        guard account != nil else { return }
        cancelSignIn()
        AccountStore.clear()
        account = nil
        info = nil
        approvals = []
        recoveryCode = nil
        needsNewPassword = false
        newPasswordPutOff = false
        usedRecoveryCode = nil
        self.notice = notice
        // The account's team leaves this phone too; the plan stays.
        TeamManager.shared.forgetAccountTeam()
    }

    // MARK: Messages

    private struct Problem: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case let problem as Problem:
            return problem.message
        case is WrongPassword:
            return "That password doesn't open your account."
        case let error as AccountAPI.ServerError:
            switch error.status {
            case 401: return "Wrong username or password."
            case 409: return "That username is taken, or the account already has 20 devices."
            case 429: return "Too many tries. Wait a while, then try again."
            case 403: return "The server refused that. Try again."
            case 400: return "The server couldn't accept that username or name."
            case 507: return "The server is full. Try again later."
            case 500...: return "The server had a problem. Try again later."
            default: return "The server refused that (error \(error.status))."
            }
        case is GroupCrypto.ProtocolError:
            return "Your account's keys couldn't be read. Check for an update to \(AppInfo.name)."
        default:
            return "Couldn't reach the server. Check your internet connection."
        }
    }
}
