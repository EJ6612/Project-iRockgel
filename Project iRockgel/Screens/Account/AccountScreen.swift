//
//  AccountScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// The account (SRS R12), opened from the Profile tab or during setup
/// (R2.2): creating one or signing in while signed out; the account's
/// devices, sign-ins, approvals, password and recovery code, the web portal,
/// signing out and deleting it while signed in.
///
/// The server is the one chosen on the Sharing screen (R11.11a) while
/// signed out, and the account's own once signed in. The app contacts it
/// only when the user does something here, or opens this screen signed in.
struct AccountScreen: View {
    private let manager = AccountManager.shared

    // Kept here, for the alert and sheet on the form: on a section, they
    // can't open while it is scrolled out of sight.
    @State private var prompt: Prompt?
    @State private var promptText = ""
    @State private var changingPassword = false
    // A new sign-in form each time the phone signs in or out. Otherwise the
    // form keeps the password typed before, ready to sign in again with one
    // tap after another device signs this phone out.
    @State private var signedOutFormID = UUID()

    private enum Sheet: Identifiable {
        case recoveryCode(String)
        case newPassword(username: String)

        var id: String {
            switch self {
            case .recoveryCode: "recovery-code"
            case .newPassword: "new-password"
            }
        }
    }

    private var sheet: Sheet? {
        if let code = manager.recoveryCode { return .recoveryCode(code) }
        if manager.needsNewPassword, !manager.newPasswordPutOff, let account = manager.account {
            return .newPassword(username: account.username)
        }
        return nil
    }

    var body: some View {
        Form {
            StatusSection(manager: manager)

            if let account = manager.account {
                SignedInSections(manager: manager, account: account, prompt: $prompt,
                                 promptText: $promptText, changingPassword: $changingPassword)
            } else if let code = manager.waitingCode {
                WaitingForApprovalSection(code: code, onCancel: manager.cancelSignIn)
            } else {
                SignedOutSections(manager: manager)
                    .id(signedOutFormID)
            }
        }
        .onChange(of: manager.account == nil) {
            signedOutFormID = UUID()
            // Not asked again after signing back in.
            prompt = nil
            changingPassword = false
        }
        .navigationTitle("Account")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            manager.isShowingAccountScreen = true
            // Signed out, the server is contacted only once the user starts
            // creating an account or signing in (SRS R14.2).
            if manager.account != nil {
                manager.loadServerInfo()
                manager.refresh()
            }
        }
        .onDisappear {
            manager.isShowingAccountScreen = false
        }
        .modifier(AccountPrompts(manager: manager, prompt: $prompt, promptText: $promptText,
                                 changingPassword: $changingPassword))
        // One sheet at a time: the recovery code first, then a new password.
        .sheet(item: Binding(get: { sheet }, set: { _ in })) { sheet in
            switch sheet {
            case let .recoveryCode(code):
                RecoveryCodeSheet(code: code, onSaved: manager.recoveryCodeSaved)
            case let .newPassword(username):
                NewPasswordSheet(manager: manager, username: username)
            }
        }
    }
}

// MARK: - Status

/// What is under way, a problem, or a notice.
private struct StatusSection: View {
    let manager: AccountManager

    var body: some View {
        if let working = manager.working {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(working)
                }
            }
        } else if let problem = manager.problem {
            Section {
                Text(problem)
                    .foregroundStyle(.red)
                Button("OK", action: manager.dismissMessages)
            }
        } else if let notice = manager.notice {
            Section {
                Text(notice)
                Button("OK", action: manager.dismissMessages)
            }
        }
    }
}

// MARK: - Signed out

private struct SignedOutSections: View {
    let manager: AccountManager

    @State private var creating = false
    @State private var useRecovery = false
    @State private var username = ""
    @State private var password = ""
    @State private var passwordAgain = ""
    @State private var deviceName = ""
    @State private var agreed = false

    private var host: String { RockgelServer.host(of: manager.server) }
    private var trimmedUsername: String { username.trimmingCharacters(in: .whitespaces) }

    private var passwordProblem: String? {
        guard creating else { return nil }
        if password.isEmpty {
            return "At least \(AccountCrypto.minimumPasswordLength) characters. A few words make a good password."
        }
        return AccountCrypto.passwordProblem(username: trimmedUsername, password: password)?.message
    }

    private var canSubmit: Bool {
        guard !manager.isBusy, !trimmedUsername.isEmpty, !password.isEmpty else { return false }
        if creating {
            return AccountCrypto.isValidUsername(trimmedUsername)
                && AccountCrypto.passwordProblem(username: trimmedUsername, password: password) == nil
                && password == passwordAgain
                && agreed
        }
        return useRecovery ? BackupCrypto.isValid(password) : true
    }

    var body: some View {
        Section {
            Text("The couple, the Day-of Coordinator and vendors sync through an account on \(host), which they can use on several devices. Your password never leaves this phone.")
            Text("Using \(AppInfo.name) on your own needs no account.")
                .foregroundStyle(.secondary)
            NavigationLink {
                SharingScreen()
            } label: {
                LabeledContent("Server", value: host)
            }
        }

        Section {
            Picker("Account", selection: $creating) {
                Text("Sign In").tag(false)
                Text("Create Account").tag(true)
            }
            .pickerStyle(.segmented)
            .onChange(of: creating) {
                // For the policy links (SRS R12.2d).
                if creating { manager.loadServerInfo() }
                useRecovery = false
                password = ""
                passwordAgain = ""
            }

            TextField("Username", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if !creating && useRecovery {
                TextField("Recovery code", text: $password)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .monospaced()
            } else {
                SecureField("Password", text: $password)
                    .textContentType(creating ? .newPassword : .password)
            }

            if creating {
                SecureField("Password again", text: $passwordAgain)
                    .textContentType(.newPassword)
            }

            TextField("This phone's name", text: $deviceName, prompt: Text(manager.defaultDeviceName))
                .textInputAutocapitalization(.words)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if creating {
                    if !trimmedUsername.isEmpty && !AccountCrypto.isValidUsername(trimmedUsername) {
                        Text("A username has 3 to 30 letters, numbers or _.")
                            .foregroundStyle(.red)
                    } else {
                        Text("Username: 3 to 30 letters, numbers or _. It can't be changed later. No email address or real name is needed.")
                    }
                    if let passwordProblem {
                        Text(passwordProblem)
                            .foregroundStyle(password.isEmpty ? Color.secondary : Color.red)
                    } else if !passwordAgain.isEmpty && password != passwordAgain {
                        Text("The passwords don't match.")
                            .foregroundStyle(.red)
                    }
                }
                Text("The phone's name is shown in your list of devices.")
            }
        }

        if creating {
            Section {
                PolicyText(server: manager.server, info: manager.serverInfo)
                Toggle("I agree to the privacy policy and terms of use of \(host).", isOn: $agreed)
            }
        }

        Section {
            Button(creating ? "Create Account" : "Sign In") {
                if creating {
                    manager.createAccount(username: trimmedUsername, password: password, deviceName: deviceName)
                } else {
                    manager.signIn(username: trimmedUsername, secret: password, recovery: useRecovery,
                                   deviceName: deviceName)
                }
            }
            .disabled(!canSubmit)

            if !creating {
                Button(useRecovery ? "Use your password instead" : "Forgot your password? Use your recovery code") {
                    useRecovery.toggle()
                    password = ""
                }
                .disabled(manager.isBusy)
            }
        }
    }
}

/// What the server keeps, with links to its privacy policy and terms of use
/// (SRS R12.2d, R14.5).
private struct PolicyText: View {
    let server: String
    let info: RockgelServer.Info?

    var body: some View {
        let policies = RockgelServer.policies(of: server, info: info)
        Text("Creating an account on \(RockgelServer.host(of: server)) means it keeps your username, your devices' names, which teams you're in, and for 30 days where you signed in from. It can't read your plan.")
        if let privacy = URL(string: policies.privacy) {
            Link("Privacy Policy", destination: privacy)
        }
        if let terms = URL(string: policies.terms) {
            Link("Terms of Use", destination: terms)
        }
    }
}

/// This phone waits for a signed-in device to approve it (SRS R12.5).
private struct WaitingForApprovalSection: View {
    let code: String
    let onCancel: () -> Void

    var body: some View {
        Section("Approve on Another Device") {
            Text("Your account asks for approval of new devices. Open \(AppInfo.name) on a device that's signed in, or the web portal, and approve this sign-in if it shows this code:")
            CodeText(code: code)
            HStack(spacing: 12) {
                ProgressView()
                Text("Waiting for approval…")
                    .foregroundStyle(.secondary)
            }
            Text("No device left? Cancel, then sign in with your recovery code.")
                .foregroundStyle(.secondary)
            Button("Cancel", role: .cancel, action: onCancel)
        }
    }
}

private struct CodeText: View {
    let code: String

    var body: some View {
        Text(code)
            .font(.system(.title, design: .monospaced).weight(.semibold))
            .textSelection(.enabled)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
    }
}

// MARK: - Signed in

/// A step that needs the password, or a yes, before it runs.
private enum Prompt: Identifiable, Equatable {
    case rename
    case signOutDevice(id: String, name: String)
    case approvalOff
    case newRecoveryCode
    case signOut
    case delete

    var id: String {
        switch self {
        case .rename: "rename"
        case let .signOutDevice(id, _): "device-\(id)"
        case .approvalOff: "approval-off"
        case .newRecoveryCode: "recovery"
        case .signOut: "sign-out"
        case .delete: "delete"
        }
    }
}

private struct SignedInSections: View {
    let manager: AccountManager
    let account: AccountState
    @Binding var prompt: Prompt?
    @Binding var promptText: String
    @Binding var changingPassword: Bool

    private var info: AccountAPI.Account? { manager.info }

    var body: some View {
        Section {
            Text("Signed in as \(account.username) on \(RockgelServer.host(of: account.server)).")
            if let created = info?.createdAt.flatMap(ServerTime.day) {
                Text("Member since \(created)")
                    .foregroundStyle(.secondary)
            }
            if manager.needsNewPassword {
                // Put off from the sheet, e.g. while offline.
                Button("Choose a New Password") { manager.newPasswordPutOff = false }
                    .disabled(manager.isBusy)
            }
        }

        Section {
            Text("Your account keeps your place in a wedding team, not your plan. Start or join a wedding team: its server keeps the team's plan, encrypted, for any phone you sign in on. Until then, keep a backup file somewhere safe.")
            NavigationLink("Backup & Restore") {
                BackupScreen()
            }
        } header: {
            Text("Your Plan Isn't in Your Account")
        }

        if !manager.approvals.isEmpty {
            Section("Waiting for Your Approval") {
                ForEach(manager.approvals) { approval in
                    ApprovalRow(approval: approval, isBusy: manager.isBusy) { approve in
                        manager.answerApproval(id: approval.id, approve: approve)
                    }
                }
            }
        }

        Section {
            Toggle(isOn: Binding(
                get: { info?.requireApproval == true },
                set: { on in
                    if on {
                        manager.setRequireApproval(true, password: nil)
                    } else {
                        open(.approvalOff)
                    }
                }
            )) {
                SubtitledText(
                    title: "Approve New Sign-ins",
                    subtitle: "A new device, or the web portal, needs a yes from one of your signed-in devices."
                )
            }
            .disabled(info == nil || manager.isBusy)
        }

        Section("Devices") {
            if let devices = info?.devices {
                ForEach(devices) { device in
                    DeviceRow(device: device, isBusy: manager.isBusy,
                              onRename: { open(.rename) },
                              onSignOut: { open(.signOutDevice(id: device.id, name: device.name)) })
                }
            } else {
                Text(account.deviceName + " (this phone)")
            }
        }

        Section("Password and Recovery Code") {
            Button("Change Password") { changingPassword = true }
            Button("Make a New Recovery Code") { open(.newRecoveryCode) }
        }
        .disabled(manager.isBusy)

        Section("Sign-ins in the Last 30 Days") {
            if let signIns = info?.signIns, !signIns.isEmpty {
                ForEach(signIns, id: \.self) { signIn in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ServerTime.time(signIn.at) ?? signIn.at)
                        Text([signIn.via, signIn.ip].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(info == nil ? "Not loaded yet." : "None.")
                    .foregroundStyle(.secondary)
            }
        }

        // SRS R12.8: the web portal, where the account can be seen and
        // managed from a browser. Its address comes from the server; every
        // Rockgel server serves it at /account.
        Section {
            Text("See your account, devices, sign-ins and teams in a web browser, such as on a computer, and delete the account there. Sign in with your username and password.")
            if let portal = URL(string: manager.portalAddress) {
                Link("Open the Web Portal", destination: portal)
            }
        } header: {
            Text("Web Portal")
        }

        Section {
            Button("Sign Out of This Phone") { open(.signOut) }
            Button("Delete Account", role: .destructive) { open(.delete) }
        }
        .disabled(manager.isBusy)
    }

    private func open(_ prompt: Prompt) {
        promptText = prompt == .rename ? account.deviceName : ""
        self.prompt = prompt
    }
}

/// The signed-in steps that need the password or a yes, and Change Password.
/// On the form, not on a section: a section scrolled out of sight can't show
/// them, and one disabled while busy would disable their buttons.
private struct AccountPrompts: ViewModifier {
    let manager: AccountManager
    @Binding var prompt: Prompt?
    @Binding var promptText: String
    @Binding var changingPassword: Bool

    func body(content: Content) -> some View {
        content
            .alert(promptTitle, isPresented: Binding(
                get: { prompt != nil && manager.account != nil },
                set: { if !$0 { prompt = nil } }
            ), presenting: prompt) { prompt in
                promptActions(prompt)
            } message: { prompt in
                Text(promptMessage(prompt))
            }
            .sheet(isPresented: $changingPassword) {
                if let account = manager.account {
                    ChangePasswordSheet(manager: manager, username: account.username)
                }
            }
    }

    private var promptTitle: String {
        switch prompt {
        case .rename: "Rename This Phone"
        case let .signOutDevice(_, name): "Sign Out \(name)?"
        case .approvalOff: "Stop Approving Sign-ins?"
        case .newRecoveryCode: "Make a New Recovery Code?"
        case .signOut: "Sign Out of This Phone?"
        case .delete: "Delete Your Account?"
        case nil: ""
        }
    }

    private func promptMessage(_ prompt: Prompt) -> String {
        switch prompt {
        case .rename:
            "Shown in your list of devices."
        case .signOutDevice:
            "It stops using your account at once. The plan stays on it. Enter your password."
        case .approvalOff:
            "New devices will then sign in with your password alone. Enter your password."
        case .newRecoveryCode:
            "Your old recovery code stops working. Enter your password."
        case .signOut:
            "This phone forgets your account's keys. The plan as it is stays on this phone."
        case .delete:
            // SRS R12.7a, R12.7d: what is deleted, and what deletion can't reach.
            """
            Your username, keys, devices and sign-in history are deleted from \(RockgelServer.host(of: manager.server)) at once, on every device. This can't be undone.

            Deleting can't reach the plan on your own devices, which stays until you delete it, or copies of the plan, with your name and changes, on other people's devices.

            Enter your password.
            """
        }
    }

    @ViewBuilder
    private func promptActions(_ prompt: Prompt) -> some View {
        switch prompt {
        case .rename:
            TextField("Name", text: $promptText)
            Button("Rename") { manager.renameDevice(promptText) }
            Button("Cancel", role: .cancel) {}
        case .signOut:
            Button("Sign Out", role: .destructive) { manager.signOut() }
            Button("Cancel", role: .cancel) {}
        default:
            SecureField("Your password", text: $promptText)
                .textContentType(.password)
            Button(confirmLabel(prompt), role: prompt == .newRecoveryCode ? nil : .destructive) {
                run(prompt, password: promptText)
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func confirmLabel(_ prompt: Prompt) -> String {
        switch prompt {
        case .signOutDevice: "Sign Out"
        case .approvalOff: "Turn Off"
        case .newRecoveryCode: "Make New Code"
        case .delete: "Delete Account"
        default: "OK"
        }
    }

    private func run(_ prompt: Prompt, password: String) {
        guard !password.isEmpty else { return }
        switch prompt {
        case let .signOutDevice(id, _): manager.signOutDevice(id: id, password: password)
        case .approvalOff: manager.setRequireApproval(false, password: password)
        case .newRecoveryCode: manager.newRecoveryCode(password: password)
        case .delete: manager.deleteAccount(password: password)
        default: break
        }
    }
}

private struct DeviceRow: View {
    let device: AccountAPI.Device
    let isBusy: Bool
    let onRename: () -> Void
    let onSignOut: () -> Void

    private var details: String {
        var parts = [ServerTime.platformName(device.platform)]
        if let used = device.lastUsed, !used.isEmpty {
            parts.append("last used \(ServerTime.day(used) ?? used)")
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack {
            Label {
                SubtitledText(title: device.current == true ? "\(device.name) (this phone)" : device.name,
                              subtitle: details)
            } icon: {
                Image(systemName: device.platform == "other" ? "globe" : "iphone")
            }
            Spacer()
            if device.current == true {
                Button("Rename", action: onRename)
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
            } else {
                Button("Sign Out", role: .destructive, action: onSignOut)
                    .buttonStyle(.borderless)
                    .disabled(isBusy)
            }
        }
    }
}

/// A sign-in waiting for this account's approval, with its code (SRS R12.5).
struct ApprovalRow: View {
    let approval: AccountAPI.Approval
    let isBusy: Bool
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(ApprovalRow.who(approval)) wants to sign in to your account")
                .font(.headline)
            Text("From \(approval.ip ?? "an unknown address"). Approve only if it shows this code, and you're the one signing in:")
            CodeText(code: approval.code)
            HStack {
                Button("Codes Match: Approve") { onAnswer(true) }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button("Decline", role: .destructive) { onAnswer(false) }
                    .buttonStyle(.bordered)
            }
            .disabled(isBusy)
        }
        .padding(.vertical, 4)
    }

    static func who(_ approval: AccountAPI.Approval) -> String {
        if approval.kind == "portal" { return "The web portal" }
        let name = approval.name?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "A new device" : name
    }
}

// MARK: - Sheets

/// The new recovery code, shown once (SRS R12.3c).
private struct RecoveryCodeSheet: View {
    let code: String
    let onSaved: () -> Void

    @State private var saved = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("If you forget your password, this code is the only way back into your account. Write it down and keep it somewhere safe. It won't be shown again.")
                    Text("If you lose both your password and this code, nobody can get your account back, not even the developer.")
                        .foregroundStyle(.red)
                }
                Section {
                    CodeText(code: BackupCrypto.format(code))
                    Button("Copy") { UIPasteboard.general.string = BackupCrypto.format(code) }
                }
                Section {
                    Toggle("I've saved my recovery code", isOn: $saved)
                    Button("Continue", action: onSaved)
                        .disabled(!saved)
                }
            }
            .navigationTitle("Your Recovery Code")
            .navigationBarTitleDisplayMode(.inline)
        }
        .interactiveDismissDisabled()
    }
}

/// Fields for a new password, with what's wrong with it.
private struct NewPasswordFields: View {
    let username: String
    @Binding var password: String
    @Binding var again: String

    static func isAcceptable(username: String, password: String, again: String) -> Bool {
        AccountCrypto.passwordProblem(username: username, password: password) == nil && password == again
    }

    var body: some View {
        Section {
            SecureField("New password", text: $password)
                .textContentType(.newPassword)
            SecureField("New password again", text: $again)
                .textContentType(.newPassword)
        } footer: {
            if password.isEmpty {
                Text("At least \(AccountCrypto.minimumPasswordLength) characters. A few words make a good password.")
            } else if let problem = AccountCrypto.passwordProblem(username: username, password: password) {
                Text(problem.message).foregroundStyle(.red)
            } else if !again.isEmpty && password != again {
                Text("The passwords don't match.").foregroundStyle(.red)
            }
        }
    }
}

/// A new password after signing in with the recovery code (SRS R12.3c).
private struct NewPasswordSheet: View {
    let manager: AccountManager
    let username: String

    @State private var password = ""
    @State private var again = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("You signed in with your recovery code. Choose a new password for \(username).")
                }
                NewPasswordFields(username: username, password: $password, again: $again)
                Section {
                    Button("Save Password") { manager.setNewPassword(password) }
                        .disabled(manager.isBusy
                                  || !NewPasswordFields.isAcceptable(username: username, password: password, again: again))
                    if let working = manager.working {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(working)
                        }
                    } else if let problem = manager.problem {
                        Text(problem).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Choose a New Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Offline, say: the Account screen offers it again.
                    Button("Later") { manager.newPasswordPutOff = true }
                        .disabled(manager.isBusy)
                }
            }
        }
        .interactiveDismissDisabled()
    }
}

/// Changing the password, proven by the current one (SRS R12.6).
private struct ChangePasswordSheet: View {
    let manager: AccountManager
    let username: String

    @Environment(\.dismiss) private var dismiss
    @State private var current = ""
    @State private var password = ""
    @State private var again = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    SecureField("Current password", text: $current)
                        .textContentType(.password)
                } footer: {
                    Text("Your other devices stay signed in.")
                }
                NewPasswordFields(username: username, password: $password, again: $again)
            }
            .navigationTitle("Change Password")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Change") {
                        manager.changePassword(current: current, new: password)
                        dismiss()
                    }
                    .disabled(current.isEmpty
                              || !NewPasswordFields.isAcceptable(username: username, password: password, again: again))
                }
            }
        }
    }
}

// MARK: - Times

/// Times and names as the server gives them, shown in the user's own way.
nonisolated enum ServerTime {
    private static let utc = TimeZone(identifier: "UTC")!

    /// A day, "2026-12-20", or the day of an RFC 3339 time.
    static func day(_ text: String) -> String? {
        if let date = try? Date(String(text.prefix(10)) + "T00:00:00Z", strategy: .iso8601) {
            var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
            style.timeZone = utc
            return date.formatted(style)
        }
        return nil
    }

    /// An RFC 3339 time, in the phone's time zone.
    static func time(_ text: String) -> String? {
        guard let date = try? Date(text, strategy: .iso8601) else { return nil }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func platformName(_ platform: String?) -> String {
        switch platform {
        case "android": "Android"
        case "ios": "iPhone or iPad"
        default: "Other"
        }
    }
}
