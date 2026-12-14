//
//  AccountScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// The account (SRS R12): signing in or creating one, the server (SRS
/// R11.11), approvals, devices, the password and recovery code, signing out
/// and deleting it.
struct AccountScreen: View {
    /// Opens Backup & Restore, for cloud backup.
    var onOpenBackup: (() -> Void)?
    /// The page's title, e.g. "Sign In" during setup.
    var title = "Account"

    private let accounts = AccountManager.shared

    var body: some View {
        Form {
            if let working = accounts.working {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text(working)
                    }
                    .accessibilityElement(children: .combine)
                }
            }

            if let code = accounts.recoveryCode {
                RecoveryCodeSection(code: code) { accounts.recoveryCodeSaved() }
            } else if let code = accounts.waitingCode {
                WaitingForApprovalSection(code: code) { accounts.cancelSignIn() }
            } else if let account = accounts.account {
                if accounts.needsNewPassword {
                    NewPasswordSection(username: account.username)
                }
                SignedInSections(account: account, onOpenBackup: onOpenBackup)
            } else {
                SignInSections()
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .disabled(accounts.isBusy)
        .task {
            if accounts.account != nil {
                await accounts.refresh()
            } else {
                await accounts.loadServerInfo()
            }
        }
        .sharingMessages(problem: accounts.problem, notice: accounts.notice) { accounts.dismissProblem() }
    }
}

// MARK: - Signed out

private struct SignInSections: View {
    private let accounts = AccountManager.shared

    @State private var creating = false
    @State private var username = ""
    @State private var password = ""
    @State private var passwordAgain = ""
    @State private var deviceName = AccountManager.shared.defaultDeviceName
    @State private var useRecovery = false
    @State private var agreed = false
    @State private var choosingServer = false

    var body: some View {
        let server = accounts.chosenServer
        Section {
            Text(
                "The couple and the Day-of Coordinator sync through an account on \(serverName(server)), "
                    + "which they can use on several devices. Your password never leaves this phone."
            )
            LabeledContent("Server") {
                Button(server == AccountManager.defaultServer ? "\(serverName(server)), the Rockgel server" : "\(serverName(server)), your own server") {
                    choosingServer = true
                }
                .multilineTextAlignment(.trailing)
            }
        }
        .sheet(isPresented: $choosingServer) {
            ChooseServerSheet()
        }

        Section {
            Picker("Account", selection: $creating) {
                Text("Sign In").tag(false)
                Text("Create Account").tag(true)
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
        }

        Section {
            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if creating {
                Text("3 to 30 letters, numbers or _. It can't be changed later.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if !creating && useRecovery {
                TextField("Recovery code", text: $password)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
            } else {
                SecureField("Password", text: $password)
                    .textContentType(creating ? .newPassword : .password)
            }
            if creating {
                if let hint = AccountCrypto.passwordHint(username: username, password: password) {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                SecureField("Password again", text: $passwordAgain)
                    .textContentType(.newPassword)
            }
            TextField("This phone's name", text: $deviceName)
        } footer: {
            Text("The phone's name is shown in your list of devices.")
        }

        if creating {
            Section {
                Text(
                    "Creating an account on \(serverName(server)) means it keeps your username, your devices' "
                        + "names, which teams you're in, and for 30 days where you signed in from. It can't read your plan."
                )
                PolicyLinks(server: server, info: accounts.serverInfo)
                Toggle("I agree to the privacy policy and terms of use of \(serverName(server)).", isOn: $agreed)
            }
            Section {
                Button("Create Account") {
                    Task {
                        let done = await accounts.createAccount(username: username, password: password, deviceName: deviceName)
                        if done { clearSecrets() }
                    }
                }
                .disabled(!canCreate)
            }
        } else {
            Section {
                Button("Sign In") {
                    Task {
                        let done = await accounts.signIn(
                            username: username, secret: password, recovery: useRecovery, deviceName: deviceName
                        )
                        if done { clearSecrets() }
                    }
                }
                .disabled(username.trimmingCharacters(in: .whitespaces).isEmpty || password.isEmpty)
                Button(useRecovery ? "Use your password instead" : "Forgot your password? Use your recovery code") {
                    useRecovery.toggle()
                    password = ""
                }
                .font(.footnote)
            }
        }
    }

    private var canCreate: Bool {
        let name = username.trimmingCharacters(in: .whitespaces)
        return AccountCrypto.isValidUsername(name)
            && AccountCrypto.passwordProblem(username: name, password: password) == nil
            && password == passwordAgain
            && agreed
    }

    private func clearSecrets() {
        password = ""
        passwordAgain = ""
    }
}

/// Choosing the server to sign in to or create an account on (SRS R11.11).
private struct ChooseServerSheet: View {
    @Environment(\.dismiss) private var dismiss
    private let accounts = AccountManager.shared
    @State private var own = AccountManager.shared.chosenServer != AccountManager.defaultServer
    @State private var address = AccountManager.shared.chosenServer == AccountManager.defaultServer
        ? "" : AccountManager.shared.chosenServer

    var body: some View {
        let defaultName = serverName(AccountManager.defaultServer)
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Your account, your team's sync and your cloud backups are all on one server. If you or "
                            + "someone you trust runs a Rockgel server, you can use it instead of \(defaultName): "
                            + "Rockgel then doesn't contact \(defaultName) at all."
                    )
                    Text(
                        "An account stays on the server it was created on, so sign in on the server you created it on. "
                            + "Everyone in a wedding team uses the same server: invites take care of that."
                    )
                    .foregroundStyle(.secondary)
                }
                Section {
                    Picker("Server", selection: $own) {
                        Text("\(defaultName), the Rockgel server").tag(false)
                        Text("Your own server").tag(true)
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    if own {
                        TextField("Server address", text: $address)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
                if let working = accounts.working {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(working)
                        }
                    }
                }
            }
            .navigationTitle("Choose a Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(own ? "Check and Use" : "Use") {
                        Task {
                            if own {
                                if await accounts.chooseServer(address) { dismiss() }
                            } else {
                                await accounts.useDefaultServer()
                                dismiss()
                            }
                        }
                    }
                    .disabled(accounts.isBusy || (own && address.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
            .sharingMessages(problem: accounts.problem, notice: nil) { accounts.dismissProblem() }
        }
    }
}

private struct WaitingForApprovalSection: View {
    let code: String
    let onCancel: () -> Void

    var body: some View {
        Section("Approve on Another Device") {
            Text(
                "Your account asks for approval of new devices. Open Rockgel on a phone that's signed in, or the web "
                    + "portal, and approve this sign-in if it shows this code:"
            )
            CodeText(code: code)
            Text("No device left? Cancel, then sign in with your recovery code.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel, action: onCancel)
        }
    }
}

/// The account recovery code, shown once (SRS R12.3c).
private struct RecoveryCodeSection: View {
    let code: String
    let onSaved: () -> Void
    @State private var written = false

    var body: some View {
        Section("Your Recovery Code") {
            Text(
                "If you forget your password, this code is the only way back into your account. Write it down and "
                    + "keep it somewhere safe. It won't be shown again."
            )
            Text(RecoveryCode.formatted(code))
                .font(.title3.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
            Button("Copy") {
                UIPasteboard.general.string = RecoveryCode.formatted(code)
            }
            Toggle("I've saved my recovery code", isOn: $written)
            Button("Continue", action: onSaved)
                .disabled(!written)
        }
    }
}

/// After signing in with the recovery code: a new password (SRS R12.3c).
private struct NewPasswordSection: View {
    let username: String
    private let accounts = AccountManager.shared
    @State private var password = ""
    @State private var again = ""

    var body: some View {
        Section("Choose a New Password") {
            Text("You signed in with your recovery code. Choose a new password for \(username).")
            SecureField("New password", text: $password)
                .textContentType(.newPassword)
            if let hint = AccountCrypto.passwordHint(username: username, password: password) {
                Text(hint)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            SecureField("New password again", text: $again)
                .textContentType(.newPassword)
            Button("Save Password") {
                Task { await accounts.setNewPassword(password) }
            }
            .disabled(AccountCrypto.passwordProblem(username: username, password: password) != nil || password != again)
        }
    }
}

// MARK: - Signed in

private enum PasswordAsk: Identifiable {
    case signOutDevice(id: String, name: String)
    case approvalOff
    case newRecoveryCode
    case delete

    var id: String {
        switch self {
        case .signOutDevice(let id, _): "device-\(id)"
        case .approvalOff: "approval"
        case .newRecoveryCode: "recovery"
        case .delete: "delete"
        }
    }

    var title: String {
        switch self {
        case .signOutDevice(_, let name): "Sign Out \(name)?"
        case .approvalOff: "Stop Approving Sign-Ins?"
        case .newRecoveryCode: "Make a New Recovery Code?"
        case .delete: "Delete Your Account?"
        }
    }

    var message: String {
        switch self {
        case .signOutDevice:
            "It stops syncing at once, and your team moves to a new key. The plan stays on it."
        case .approvalOff:
            "New devices will then sign in with your password alone."
        case .newRecoveryCode:
            "Your old recovery code stops working."
        case .delete:
            "Your account, its backups and its place in your wedding team are deleted from the server at once, "
                + "on every device. This can't be undone. The plan stays on your phones."
        }
    }

    var confirm: String {
        switch self {
        case .signOutDevice: "Sign Out"
        case .approvalOff: "Turn Off"
        case .newRecoveryCode: "Make New Code"
        case .delete: "Delete"
        }
    }
}

private struct SignedInSections: View {
    let account: AccountState
    let onOpenBackup: (() -> Void)?

    private let accounts = AccountManager.shared
    @State private var passwordAsk: PasswordAsk?
    @State private var password = ""
    @State private var renaming = false
    @State private var newName = ""
    @State private var changingPassword = false
    @State private var confirmSignOut = false

    var body: some View {
        let info = accounts.info
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text(account.username)
                    .font(.title3.weight(.semibold))
                Text("On \(serverName(account.server))")
                if let since = info.flatMap({ serverDayText($0.createdAt) }) {
                    Text("Member since \(since)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }

        if !CloudBackup.isOn {
            Section("Your Plan Isn't in Your Account") {
                Text(
                    "Your account keeps your place in your wedding team, not your plan. On a new phone, signing in "
                        + "gets the plan only from another phone in your team. Turn on cloud backup to keep a copy you "
                        + "can restore on any phone."
                )
                if let onOpenBackup {
                    Button("Set Up Cloud Backup", action: onOpenBackup)
                }
            }
        }

        if !accounts.approvals.isEmpty {
            Section("Waiting for Your Approval") {
                ForEach(accounts.approvals) { approval in
                    ApprovalRow(approval: approval)
                }
            }
        }

        Section("Devices") {
            Toggle(isOn: Binding(
                get: { info?.requireApproval ?? false },
                set: { on in
                    if on {
                        Task { await accounts.setRequireApproval(true, password: nil) }
                    } else {
                        passwordAsk = .approvalOff
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Approve New Sign-Ins")
                    Text("A new device, or the web portal, needs a yes from one of your signed-in devices.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .disabled(info == nil)

            ForEach(info?.devices ?? []) { device in
                DeviceRow(device: device) {
                    if device.current {
                        newName = account.deviceName
                        renaming = true
                    } else {
                        passwordAsk = .signOutDevice(id: device.id, name: device.name.isEmpty ? "that device" : device.name)
                    }
                }
            }
        }

        if let signIns = info?.signIns, !signIns.isEmpty {
            Section("Recent Sign-Ins") {
                ForEach(Array(signIns.enumerated()), id: \.offset) { _, signIn in
                    Text(
                        [signIn.at.flatMap(serverTimeText) ?? signIn.at, signIn.via, signIn.ip]
                            .compactMap { $0 }
                            .joined(separator: " · ")
                    )
                    .font(.footnote)
                }
            }
        }

        Section("Security") {
            Button("Change Password") { changingPassword = true }
            Button("Make a New Recovery Code") { passwordAsk = .newRecoveryCode }
        }

        Section {
            let served: String? = accounts.serverInfo?.portal.flatMap { $0.hasPrefix(account.server) ? $0 : nil }
            let portal: String = served ?? (account.server + "/account")
            if let url = URL(string: portal) {
                Link("Open the Web Portal", destination: url)
            }
        } footer: {
            Text(
                "See your account, devices, sign-ins and teams in a web browser, such as on a computer, and delete "
                    + "cloud backups or the account there. Sign in with your username and password."
            )
        }

        Section {
            Button("Sign Out of This Phone") { confirmSignOut = true }
            Button("Delete Account", role: .destructive) { passwordAsk = .delete }
        }
        .alert("Sign Out of This Phone?", isPresented: $confirmSignOut) {
            Button("Sign Out", role: .destructive) { Task { await accounts.signOut() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This phone stops syncing with your team, and forgets your account's keys. The plan as it is stays on this phone.")
        }
        .alert(passwordAsk?.title ?? "", isPresented: Binding(isPresent: $passwordAsk), presenting: passwordAsk) { ask in
            SecureField("Your password", text: $password)
            Button(ask.confirm, role: ask.id == "delete" ? .destructive : nil) {
                let typed = password
                password = ""
                Task { await run(ask, password: typed) }
            }
            .disabled(password.isEmpty)
            Button("Cancel", role: .cancel) { password = "" }
        } message: { ask in
            Text(ask.message)
        }
        .alert("Rename This Phone", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { Task { await accounts.renameDevice(newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $changingPassword) {
            ChangePasswordSheet(username: account.username)
        }
    }

    private func run(_ ask: PasswordAsk, password: String) async {
        switch ask {
        case .signOutDevice(let id, _): await accounts.signOutDevice(id, password: password)
        case .approvalOff: await accounts.setRequireApproval(false, password: password)
        case .newRecoveryCode: await accounts.newRecoveryCode(password: password)
        case .delete: await accounts.deleteAccount(password: password)
        }
    }
}

private struct DeviceRow: View {
    let device: CloudAPI.AccountDevice
    let action: () -> Void

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(device.current ? "\(device.name) (this phone)" : device.name)
                let details = [platformName(device.platform), device.lastUsed.isEmpty ? nil : "last used \(serverDayText(device.lastUsed) ?? device.lastUsed)"]
                    .compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: " · "))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Button(device.current ? "Rename" : "Sign Out", action: action)
                .buttonStyle(.borderless)
        }
    }

    private func platformName(_ platform: String) -> String? {
        switch platform {
        case "android": "Android"
        case "ios": "iPhone or iPad"
        case "web": "Web portal"
        case "": nil
        default: platform
        }
    }
}

/// A sign-in waiting for this account's approval (SRS R12.5).
private struct ApprovalRow: View {
    let approval: CloudAPI.Approval
    private let accounts = AccountManager.shared

    var body: some View {
        let who = approval.kind == "portal" ? "The web portal" : (approval.name.isEmpty ? "A new device" : approval.name)
        VStack(alignment: .leading, spacing: 8) {
            Text("\(who) wants to sign in to your account")
                .font(.headline)
            Text("From \(approval.ip). Approve only if it shows this code, and you're the one signing in:")
            CodeText(code: approval.code)
            HStack {
                Button("Codes Match: Approve") { Task { await accounts.answerApproval(approval.id, approve: true) } }
                    .buttonStyle(.borderedProminent)
                Button("Decline") { Task { await accounts.answerApproval(approval.id, approve: false) } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct ChangePasswordSheet: View {
    let username: String
    @Environment(\.dismiss) private var dismiss
    private let accounts = AccountManager.shared
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Current password", text: $current)
                        .textContentType(.password)
                    SecureField("New password", text: $new)
                        .textContentType(.newPassword)
                    SecureField("New password again", text: $again)
                        .textContentType(.newPassword)
                } footer: {
                    Text(AccountCrypto.passwordHint(username: username, password: new) ?? "Your other devices stay signed in.")
                }
            }
            .navigationTitle("Change Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") {
                        let (old, password) = (current, new)
                        dismiss()
                        Task { await accounts.changePassword(current: old, newPassword: password) }
                    }
                    .disabled(
                        current.isEmpty || new != again
                            || AccountCrypto.passwordProblem(username: username, password: new) != nil
                    )
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        AccountScreen()
    }
}
