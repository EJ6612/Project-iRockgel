//
//  AccountManager.swift
//  Project iRockgel
//

import Foundation
import Observation
import UIKit

extension StorageKeys {
    /// The server chosen while signed out (SRS R11.11a); none means the Rockgel server.
    static let accountServer = "account_server"
}

/// The account on this device (SRS R12): creating one, signing in and out,
/// approvals, devices, the password and recovery code, and deleting it. The
/// account's team is synced by `TeamManager`.
///
/// The password never leaves the device, and isn't kept: each step that
/// needs it asks for it again.
@Observable
@MainActor
final class AccountManager {
    static let shared = AccountManager()

    /// The Rockgel project's own server (SRS R11.11a).
    nonisolated static let defaultServer = "https://rockgel.ej6612.dev"

    /// The signed-in account, or nil.
    private(set) var account: AccountState?

    /// What is under way, in words, e.g. "Checking your password…"; nil if nothing.
    private(set) var working: String?
    /// The last step's problem, in words for the user.
    var problem: String?
    /// Something to tell the user that isn't a problem, e.g. "Signed out".
    var notice: String?
    /// The account as the server describes it: devices, sign-ins, the approval setting.
    private(set) var info: CloudAPI.Account?
    /// Sign-ins waiting for this account's approval (SRS R12.5).
    private(set) var approvals: [CloudAPI.Approval] = []
    /// The code to show while this device waits for approval.
    private(set) var waitingCode: String?
    /// A new recovery code to show once, until the user says it's saved.
    private(set) var recoveryCode: String?
    /// Signed in with the recovery code: ask for a new password (SRS R12.3c).
    private(set) var needsNewPassword = false
    /// The server's description, for the consent screen's links (SRS R14.5).
    private(set) var serverInfo: CloudAPI.Info?
    /// The server to sign in to or create an account on while signed out:
    /// the Rockgel server, or the user's own (SRS R11.11a).
    private(set) var chosenServer: String

    var isBusy: Bool { working != nil }

    /// The server everything online uses: the account's, or the chosen one
    /// while signed out (SRS R11.11d).
    var server: String { account?.server ?? chosenServer }

    private let steps = AsyncLock()
    @ObservationIgnored private var pendingSignIn: Accounts.PendingSignIn?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    // Only while asking for a new password after signing in with it.
    @ObservationIgnored private var usedRecoveryCode: String?

    private var teams: TeamManager { TeamManager.shared }

    private init() {
        account = SharingStore.loadAccount()
        chosenServer = UserDefaults.standard.string(forKey: StorageKeys.accountServer)
            .flatMap(InviteLink.normalizeServer) ?? Self.defaultServer
    }

    /// A suggested name for this device, e.g. "iPhone".
    var defaultDeviceName: String {
        String(UIDevice.current.model.prefix(NewDevice.maxNameCharacters))
    }

    /// Runs `work` as one step, showing `working` and turning a failure into a problem.
    ///
    /// - Returns: true if it worked.
    @discardableResult
    private func step(_ working: String, _ work: () async throws -> Void) async -> Bool {
        await steps.run {
            self.working = working
            problem = nil
            notice = nil
            defer { self.working = nil }
            do {
                try await work()
                return true
            } catch is CancellationError {
                return false
            } catch {
                problem = describe(error)
                return false
            }
        }
    }

    func dismissProblem() {
        problem = nil
        notice = nil
    }

    /// Fetches the server's description for the consent screen's links.
    func loadServerInfo() async {
        if serverInfo != nil { return }
        let server = server
        guard let info = try? await CloudAPI(server).info() else { return }
        // Not if another server was chosen meanwhile.
        if self.server == server { serverInfo = info }
    }

    private func newDevice(_ name: String) -> NewDevice {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return NewDevice(id: SwiftDataPlan.deviceID(), name: trimmed.isEmpty ? defaultDeviceName : trimmed)
    }

    private func save(_ account: AccountState?) {
        SharingStore.saveAccount(account)
        self.account = account
    }

    // MARK: Creating an account and signing in (SRS R12.2, R12.4)

    /// Creates an account, after the user agreed to the server's privacy
    /// policy and terms of use. The recovery code is then shown once.
    @discardableResult
    func createAccount(username: String, password: String, deviceName: String) async -> Bool {
        let server = server
        return await step("Creating your account… This takes a few seconds.") {
            try await checkServer(server)
            let code = RecoveryCode.generate()
            let account = try await Accounts.create(
                server: server,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                recoveryCode: code,
                device: newDevice(deviceName)
            )
            save(account)
            recoveryCode = code
            await afterSignIn(account)
        }
    }

    /// The user has written down the new recovery code.
    func recoveryCodeSaved() {
        recoveryCode = nil
    }

    /// Signs in with the password, or the recovery code if `recovery`. With
    /// the account's approval setting on, this device then shows a code and
    /// waits for a signed-in device to approve (SRS R12.5).
    @discardableResult
    func signIn(username: String, secret: String, recovery: Bool, deviceName: String) async -> Bool {
        let server = server
        return await step("Checking your password…") {
            try await checkServer(server)
            let progress = try await Accounts.signIn(
                server: server,
                username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                secret: secret,
                recovery: recovery,
                device: newDevice(deviceName)
            )
            switch progress {
            case .done(let account):
                save(account)
                if recovery {
                    usedRecoveryCode = secret
                    needsNewPassword = true
                }
                await afterSignIn(account)
            case .needsApproval(let pending):
                pendingSignIn = pending
                waitingCode = pending.code
                waitForApproval()
            }
        }
    }

    private func waitForApproval() {
        waiting?.cancel()
        waiting = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let pending = pendingSignIn else { return }
                let done: AccountState?
                do {
                    done = try await Accounts.poll(pending)
                } catch let error as ServerError where error.isGone {
                    pendingSignIn = nil
                    waitingCode = nil
                    problem = "The sign-in wasn't approved in time, or was declined. Try again."
                    return
                } catch {
                    continue // Tried again in a moment.
                }
                guard let done else { continue }
                pendingSignIn = nil
                save(done)
                waitingCode = nil
                await steps.run { await afterSignIn(done) }
                return
            }
        }
    }

    /// Stops waiting for approval.
    func cancelSignIn() {
        waiting?.cancel()
        pendingSignIn = nil
        waitingCode = nil
    }

    /// Sets a new password after signing in with the recovery code (SRS R12.3c).
    @discardableResult
    func setNewPassword(_ newPassword: String) async -> Bool {
        await step("Saving your new password…") {
            guard let account, let code = usedRecoveryCode else { return }
            try await Accounts.changePassword(account, proof: code, recovery: true, newPassword: newPassword)
            usedRecoveryCode = nil
            needsNewPassword = false
            notice = "Your password was changed."
        }
    }

    // A team already in the keyring comes to this device too (SRS R12.4b).
    private func afterSignIn(_ account: AccountState) async {
        await teams.adoptKeyring(account)
        try? await refreshLocked()
    }

    // MARK: Choosing the server (SRS R11.11)

    /// Chooses the server to sign in to or create an account on, after
    /// checking that it is a Rockgel server over HTTPS with an API this
    /// version of the app speaks (SRS R11.11b). An account stays on its
    /// server, so this is only while signed out.
    @discardableResult
    func chooseServer(_ address: String) async -> Bool {
        await step("Checking the server…") {
            if account != nil {
                throw SharingProblem("Sign out first: an account stays on the server it was created on.")
            }
            let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let server = InviteLink.normalizeServer(typed.contains("://") ? typed : "https://" + typed) else {
                throw SharingProblem(
                    "Enter the server's address, such as https://rockgel.example.com. Rockgel only uses servers over HTTPS."
                )
            }
            try await checkServer(server)
            saveServer(server)
        }
    }

    /// Goes back to the Rockgel server.
    func useDefaultServer() async {
        guard account == nil else { return }
        saveServer(Self.defaultServer)
        serverInfo = nil
        problem = nil
        await loadServerInfo()
    }

    /// Signs in on the server an invite is for (SRS R11.11d), while signed
    /// out: the account the invite needs must be on that server.
    func useServer(of link: InviteLink) {
        guard let server = link.server, account == nil, server != chosenServer else { return }
        saveServer(server)
        serverInfo = nil
        Task { await loadServerInfo() }
    }

    private func saveServer(_ server: String) {
        if server == Self.defaultServer {
            UserDefaults.standard.removeObject(forKey: StorageKeys.accountServer)
        } else {
            UserDefaults.standard.set(server, forKey: StorageKeys.accountServer)
        }
        chosenServer = server
    }

    private func checkServer(_ server: String) async throws {
        let info: CloudAPI.Info
        do {
            info = try await CloudAPI(server).info()
        } catch let error as URLError where isCertificateProblem(error) {
            throw SharingProblem("Couldn't connect to that server securely. Its HTTPS certificate isn't trusted by this phone.")
        } catch is URLError {
            throw SharingProblem("Couldn't reach that server. Check the address and your internet connection.")
        } catch {
            // Refused, not JSON, or not the info the API describes.
            throw SharingProblem("That address isn't a Rockgel server.")
        }
        guard info.service == CloudAPI.service else { throw SharingProblem("That address isn't a Rockgel server.") }
        guard info.apiVersion == CloudAPI.apiVersion else {
            throw SharingProblem("That server needs a different version of Rockgel. Check for an update.")
        }
        serverInfo = info
    }

    // MARK: The account (SRS R12.4–R12.6)

    /// Reloads the account's devices, sign-ins and waiting approvals.
    func refresh() async {
        await step("Loading your account…") { try await refreshLocked() }
    }

    /// Checks quietly for sign-ins waiting for approval, e.g. when the app comes on screen (SRS R12.5).
    func checkApprovals() async {
        guard let account else { return }
        do {
            approvals = try await CloudAPI(account.server).approvals(key: try account.key)
        } catch let error as ServerError where error.isUnauthorized {
            onSignedOutElsewhere()
        } catch {
            // Offline: checked again next time.
        }
    }

    private func refreshLocked() async throws {
        guard let account else { return }
        let api = CloudAPI(account.server)
        do {
            let key = try account.key
            info = try await api.account(key: key)
            approvals = try await api.approvals(key: key)
        } catch let error as ServerError where error.isUnauthorized {
            onSignedOutElsewhere()
        }
    }

    /// Approves or declines a sign-in, once the user compared the code (SRS R12.5).
    func answerApproval(_ id: String, approve: Bool) async {
        await step(approve ? "Approving…" : "Declining…") {
            guard let account else { return }
            do {
                try await CloudAPI(account.server).answerApproval(key: try account.key, id: id, approve: approve)
            } catch let error as ServerError where error.isGone {
                // Already answered, or expired.
            }
            try await refreshLocked()
        }
    }

    @discardableResult
    func renameDevice(_ name: String) async -> Bool {
        await step("Renaming…") {
            guard var account else { return }
            let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(NewDevice.maxNameCharacters))
            guard !trimmed.isEmpty else { return }
            try await CloudAPI(account.server).renameDevice(key: try account.key, name: trimmed)
            account.deviceName = trimmed
            save(account)
            try await refreshLocked()
        }
    }

    /// Signs out another of the account's devices (SRS R12.4e). The team then moves to a new key.
    @discardableResult
    func signOutDevice(_ deviceId: String, password: String) async -> Bool {
        await step("Signing that device out…") {
            guard let account else { return }
            let loginKey = try await Accounts.loginKey(account, password: password)
            try await CloudAPI(account.server).signOutDevice(key: try account.key, deviceID: deviceId, currentLoginKey: loginKey)
            try await refreshLocked()
            // The team replaces its key at a partner's next sync.
            teams.syncSoon()
        }
    }

    /// Turns the approval setting on or off; off needs the password (SRS R12.5).
    @discardableResult
    func setRequireApproval(_ on: Bool, password: String?) async -> Bool {
        await step("Saving…") {
            guard let account else { return }
            var loginKey: Data?
            if !on, let password {
                loginKey = try await Accounts.loginKey(account, password: password)
            }
            try await CloudAPI(account.server).setRequireApproval(key: try account.key, on: on, currentLoginKey: loginKey)
            try await refreshLocked()
        }
    }

    /// Changes the password, proven by the current one (SRS R12.6). Other devices stay signed in.
    @discardableResult
    func changePassword(current: String, newPassword: String) async -> Bool {
        await step("Changing your password… This takes a few seconds.") {
            guard let account else { return }
            try await Accounts.changePassword(account, proof: current, recovery: false, newPassword: newPassword)
            notice = "Your password was changed."
        }
    }

    /// Makes a new recovery code, proven by the password; the old one stops working (SRS R12.3c).
    @discardableResult
    func newRecoveryCode(password: String) async -> Bool {
        await step("Making a new recovery code…") {
            guard let account else { return }
            let code = RecoveryCode.generate()
            try await Accounts.changeRecoveryCode(account, password: password, newCode: code)
            recoveryCode = code
        }
    }

    /// Signs this device out (SRS R12.4e). Its keys for the account and its
    /// team are deleted; the plan stays on it. The team removes the device at
    /// a partner's next sync.
    @discardableResult
    func signOut() async -> Bool {
        await step("Signing out…") {
            guard let account else { return }
            do {
                try await CloudAPI(account.server).signOut(key: try account.key)
            } catch let error as ServerError where error.isUnauthorized {
                // Already signed out elsewhere.
            }
            await forget("You're signed out. The plan stays on this phone.")
        }
    }

    /// Deletes the account at once (SRS R12.7). The team doesn't need
    /// telling: partners' devices see the account gone from the server's
    /// member list and remove the member ("Leaving"). Nothing changes here
    /// until the server has accepted the password.
    @discardableResult
    func deleteAccount(password: String) async -> Bool {
        await step("Deleting your account…") {
            guard let account else { return }
            let loginKey = try await Accounts.loginKey(account, password: password)
            try await CloudAPI(account.server).deleteAccount(key: try account.key, currentLoginKey: loginKey)
            await forget("Your account was deleted. The plan stays on this phone.")
        }
    }

    /// The server no longer knows this device's key: it was signed out from elsewhere.
    func onSignedOutElsewhere() {
        guard account != nil else { return }
        Task { await forget("This phone was signed out of your account. The plan stays on this phone.") }
    }

    private func forget(_ message: String) async {
        await teams.forgetAccountTeam()
        save(nil)
        // Cloud backup needs the account (SRS R11.7a): it stops with it.
        CloudBackup.turnOff()
        info = nil
        approvals = []
        waitingCode = nil
        recoveryCode = nil
        needsNewPassword = false
        notice = message
    }

    /// Saves a newer copy of the account (a changed keyring), for `TeamManager`.
    func saveAccount(_ updated: AccountState) {
        if account?.accountId == updated.accountId { save(updated) }
    }

    /// True if `link` needs an account (SRS R12.1a) and this device has none on its server.
    func needsAccount(for link: InviteLink) -> Bool {
        guard link.needsAccount else { return false }
        guard let account else { return true }
        return account.server != link.server
    }

    private func describe(_ error: Error) -> String {
        switch error {
        case let problem as SharingProblem:
            return problem.message
        case is WrongPasswordError:
            return "That password doesn't open your account."
        case let error as ServerError:
            if error.isUnauthorized { return "Wrong username or password." }
            if error.isConflict { return "That username is taken, or the account already has 20 devices." }
            if error.isTooManyRequests { return "Too many tries. Wait a while, then try again." }
            switch error.status {
            case 403: return "The server refused that. Try again."
            case 400: return "The server couldn't accept that username or name."
            case 507: return "The server is full. Try again later."
            case 500...: return "The server had a problem. Try again later."
            default: return "The server refused that (error \(error.status))."
            }
        case let error as GroupProtocolError where error == .unknownFormat:
            return "Update Rockgel to use this account."
        case is GroupProtocolError:
            return "Your account's keys couldn't be read."
        case is URLError:
            return "Couldn't reach the server. Check your internet connection."
        default:
            return "Something went wrong: \(error.localizedDescription)"
        }
    }
}
