//
//  SharingScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// Sharing (SRS R11), opened from the Profile tab (SRS R2.7): the wedding
/// team. With no team, it starts one or joins one with an invite, and
/// chooses the Rockgel server (SRS R11.11). In a team, it lists the members,
/// makes invites, approves join requests, syncs and leaves.
struct SharingScreen: View {
    private let team = TeamManager.shared
    private let accounts = AccountManager.shared

    var body: some View {
        Form {
            if let state = team.state {
                if state.removed {
                    EndedTeamSection(state: state)
                } else {
                    TeamSections(state: state)
                }
            } else if let pending = team.pendingJoin {
                WaitingToJoinSection(pending: pending)
            } else {
                NoTeamSections()
            }

            if let working = team.working {
                Section {
                    HStack {
                        ProgressView()
                        Text(working)
                            .padding(.leading, 8)
                    }
                }
            }
            if let problem = team.problem {
                Section {
                    Text(problem)
                        .foregroundStyle(.red)
                }
            }
            if let notice = team.notice {
                Section {
                    Text(notice)
                }
            }
        }
        .navigationTitle("Sharing")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { team.screenShown(true) }
        .onDisappear {
            team.screenShown(false)
            team.dismissMessages()
        }
    }
}

// MARK: No team

private struct NoTeamSections: View {
    private let team = TeamManager.shared
    private let accounts = AccountManager.shared
    @State private var confirmingStart = false
    @State private var joining = false

    var body: some View {
        Section {
            Text("Bring your partner, Day-of Coordinator and family into a wedding team, and keep everyone's plan up to date through a Rockgel server, encrypted so only your team can read it.")
            Button("Start a Wedding Team") { confirmingStart = true }
                .disabled(team.isBusy || accounts.account == nil)
            Button("I Have an Invite") { joining = true }
                .disabled(team.isBusy)
        } footer: {
            if accounts.account == nil {
                Text("Starting a team needs an account, on the Account screen. Family joining as viewers don't need one.")
            }
        }

        if accounts.account == nil {
            Section {
                NavigationLink("Account") { AccountScreen() }
            }
        }

        ServerSection()

        Section {
            Text("You can also share your plans with a backup file from Backup & Restore.")
                .foregroundStyle(.secondary)
        }
        .sheet(isPresented: $confirmingStart) {
            StartTeamConsent(server: accounts.account?.server ?? accounts.server) {
                confirmingStart = false
                team.createTeam()
            }
        }
        .sheet(isPresented: $joining) {
            JoinSheet { link, name in
                joining = false
                team.startJoin(link, name: name)
            }
        }
    }
}

/// What starting a team means, naming the server (SRS R11.4a, R11.11c).
private struct StartTeamConsent: View {
    let server: String
    let start: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Your wedding team will sync through **\(RockgelServer.host(of: server))**. Everything the team shares is encrypted on this phone before it's sent, so the server can't read your plan.")
                    Text("The server keeps your team's encrypted plan (the team cloud), so new members and new phones can load it, and deletes messages once everyone has them.")
                    Text("The sync method can't be changed once the team is started.")
                        .foregroundStyle(.secondary)
                }
                Section {
                    Button("Agree and Start the Team", action: start)
                        .bold()
                }
            }
            .navigationTitle("Start a Team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// Paste or scan an invite, then agree to joining through its server (SRS R11.2c, R11.2e).
private struct JoinSheet: View {
    let join: (InviteLink, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var name = UserProfile.loadSaved().partnerOneName
    @State private var scanning = false

    private var link: InviteLink? { InviteLink.parse(text) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Invite link", text: $text, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .lineLimit(1...4)
                    // The system's paste button, which doesn't ask permission to paste.
                    PasteButton(payloadType: String.self) { strings in
                        if let pasted = strings.first { text = pasted }
                    }
                    if InviteScanner.isAvailable {
                        Button("Scan the QR Code") { scanning = true }
                    }
                } header: {
                    Text("Invite")
                } footer: {
                    if !text.isEmpty && link == nil {
                        Text("That isn't a Rockgel invite link. Copy the whole link and try again.")
                            .foregroundStyle(.red)
                    }
                }

                if let link {
                    Section("Your Name") {
                        TextField("Your name", text: $name)
                            .textContentType(.givenName)
                    }
                    Section {
                        if let server = link.server {
                            Text("You're joining as a **\(link.role.label)**. Joining sends an encrypted request through **\(RockgelServer.host(of: server))**, and the team's plan then syncs through it. The server can't read the plan.")
                            if link.needsAccount {
                                Text("A \(link.role.label.lowercased()) joins with an account on that server.")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text("Joining a Wi-Fi-only team comes in a later update of \(AppInfo.name).")
                        }
                        Button("Agree and Ask to Join") { join(link, name) }
                            .bold()
                            .disabled(link.server == nil)
                    }
                }
            }
            .navigationTitle("Join a Team")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .sheet(isPresented: $scanning) {
                InviteScanner { scanned in
                    text = scanned
                    scanning = false
                }
                .ignoresSafeArea()
            }
        }
    }
}

/// A join waiting for the inviter: both phones show the same code (SRS R11.2d).
private struct WaitingToJoinSection: View {
    let pending: PendingJoin
    private let team = TeamManager.shared

    var body: some View {
        Section {
            Text("Waiting for the person who invited you to approve.")
            LabeledContent("Code", value: Self.spaced(pending.code))
                .font(.title2.monospacedDigit())
            Text("Check that their phone shows the same code before they approve.")
                .foregroundStyle(.secondary)
            Button("Check Now") { team.checkJoin() }
                .disabled(team.isBusy)
            Button("Cancel Joining", role: .destructive) { team.cancelJoin() }
                .disabled(team.isBusy)
        } header: {
            Text("Joining as \(pending.role.label)")
        }
    }

    static func spaced(_ code: String) -> String {
        code.count == 6 ? "\(code.prefix(3)) \(code.suffix(3))" : code
    }
}

/// The server sharing will use, while there's no team (SRS R11.11a, R11.11b).
private struct ServerSection: View {
    @AppStorage(TeamKeys.server) private var savedServer = ""
    private let accounts = AccountManager.shared
    @State private var usesOwnServer = false
    @State private var typedAddress = ""
    @State private var isChecking = false
    @State private var problem: String?

    private var currentServer: String {
        RockgelServer.normalize(savedServer) ?? RockgelServer.defaultAddress
    }

    var body: some View {
        Section {
            if let account = accounts.account {
                // An account stays on its server (SRS R12.1b).
                LabeledContent("Using", value: RockgelServer.host(of: account.server))
                Text("You're signed in to an account on this server, and an account stays on the server it was created on. Sign out on the Account screen to choose another.")
                    .foregroundStyle(.secondary)
            } else {
                Picker("Server", selection: $usesOwnServer) {
                    Text("Rockgel Server").tag(false)
                    Text("My Own Server").tag(true)
                }
                .pickerStyle(.segmented)
                .onChange(of: usesOwnServer) { _, ownServer in
                    problem = nil
                    if !ownServer {
                        RockgelServer.save(RockgelServer.defaultAddress)
                        savedServer = ""
                    }
                }
                if usesOwnServer {
                    TextField("https://rockgel.example.com", text: $typedAddress)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)
                        .onSubmit(check)
                    Button(action: check) {
                        HStack {
                            Text("Check and Save")
                            if isChecking {
                                Spacer()
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isChecking || typedAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if let problem {
                    Text(problem)
                        .foregroundStyle(.red)
                }
                LabeledContent("Using", value: RockgelServer.host(of: currentServer))
            }
        } header: {
            Text("Server")
        } footer: {
            Text("A wedding team uses one server, chosen by the partner who starts it, and invites carry its address. Anyone can run their own copy of the open-source Rockgel server. With your own server chosen, \(AppInfo.name) never contacts the Rockgel server.")
        }
        .onAppear {
            usesOwnServer = currentServer != RockgelServer.defaultAddress
            if usesOwnServer { typedAddress = currentServer }
        }
    }

    /// Saves the typed address if it's a compatible Rockgel server over HTTPS (SRS R11.11b).
    private func check() {
        guard !isChecking else { return }
        problem = nil
        isChecking = true
        let typed = typedAddress
        Task {
            defer { isChecking = false }
            do {
                let (address, _) = try await RockgelServer.check(typed: typed)
                RockgelServer.save(address)
                savedServer = address == RockgelServer.defaultAddress ? "" : address
                typedAddress = address
            } catch let checkProblem as RockgelServer.CheckProblem {
                problem = checkProblem.message
            } catch {
                problem = RockgelServer.CheckProblem.unreachable.message
            }
        }
    }
}

// MARK: In a team

private struct TeamSections: View {
    let state: GroupState
    private let team = TeamManager.shared
    @State private var confirmingLeave = false
    @State private var showingInvite: MyInvite?
    @State private var removing: Member?

    /// A partner can remove any other member but a vendor account (SRS R11.6f).
    private func canRemove(_ member: Member) -> Bool {
        state.role == .partner && member.id != state.myId && member.role != .vendor
    }

    private var sortedRoster: [Member] {
        let order: [TeamRole] = [.partner, .coordinator, .viewer, .vendor]
        return state.roster.sorted {
            ((order.firstIndex(of: $0.role) ?? 0), $0.name) < ((order.firstIndex(of: $1.role) ?? 0), $1.name)
        }
    }

    var body: some View {
        Section {
            // The sync method, fixed for the team's life (SRS R13.1c).
            LabeledContent("Sync", value: "Online through \(RockgelServer.host(of: state.group.server ?? ""))")
            LabeledContent("Your role", value: state.role.label)
            if let partner = state.otherPartner, state.role == .partner {
                LabeledContent("Paired with", value: partner.name.isEmpty ? "Your partner" : partner.name)
            }
            LabeledContent("Last synced") {
                if state.lastSyncAt > 0 {
                    Text(Date(timeIntervalSince1970: TimeInterval(state.lastSyncAt) / 1000), style: .relative)
                        + Text(" ago")
                } else {
                    Text("Not yet")
                }
            }
            if let changes = team.lastSyncChanges, changes > 0 {
                Text(changes == 1 ? "1 change came in." : "\(changes) changes came in.")
                    .foregroundStyle(.secondary)
            }
            Button("Sync Now") { team.syncNow() }
                .disabled(team.isBusy)
        } header: {
            Text("Wedding Team")
        } footer: {
            if state.roster.isEmpty {
                Text("Loading the team's plan. It comes from a partner's or the coordinator's phone, so it arrives once one of them has synced.")
            }
        }

        WifiSection()

        // Online sync stops after the wedding (SRS R11.4f).
        if let last = team.syncLastDay {
            Section {
                LabeledContent("Syncing stops", value: "End of \(last.formatted(date: .abbreviated, time: .omitted))")
                if state.role == .partner && state.syncExtended != true {
                    Button("Keep Syncing 30 More Days") { team.extendSync() }
                        .disabled(team.isBusy)
                }
            } footer: {
                Text(state.syncExtended == true
                     ? "A partner kept syncing on for 30 more days. When it stops, the plan stays on every phone."
                     : "Syncing stops 15 days after the wedding. A partner can keep it on for 30 more days, once. The plan stays on every phone.")
            }
        }

        if !state.roster.isEmpty {
            Section {
                ForEach(sortedRoster) { member in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(member.name.isEmpty ? "Unnamed" : member.name)
                            Text(member.role.label)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if member.id == state.myId {
                            Text("You")
                                .foregroundStyle(.secondary)
                        } else if state.left.contains(member.id) {
                            Text("Leaving")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        if canRemove(member) {
                            Button("Remove", role: .destructive) { removing = member }
                        }
                    }
                    .contextMenu {
                        if canRemove(member) {
                            Button("Remove from Team", systemImage: "person.badge.minus", role: .destructive) {
                                removing = member
                            }
                        }
                    }
                }
            } header: {
                Text("Members")
            } footer: {
                if state.role == .partner && state.roster.contains(where: canRemove) {
                    Text("Swipe a member to remove them. The team moves to a new key they don't have, so they stop getting the plan.")
                }
            }
            .confirmationDialog(
                "Remove \(removing.map { $0.name.isEmpty ? "this member" : $0.name } ?? "")?",
                isPresented: Binding(isPresent: $removing), titleVisibility: .visible, presenting: removing
            ) { member in
                Button("Remove from Team", role: .destructive) { team.removeMember(member.id) }
            } message: { _ in
                Text("They stop getting changes to the plan. What they already have stays on their phone.")
            }
        }

        if state.role == .partner && !state.roster.isEmpty {
            Section {
                ForEach(state.myInvites) { invite in
                    InviteRow(invite: invite, progress: team.inviteProgress[invite.id] ?? .waiting) {
                        showingInvite = invite
                    }
                }
                Menu("Invite Someone") {
                    ForEach([TeamRole.partner, .coordinator, .viewer]) { role in
                        Button(role.label) { team.createInvite(role: role) }
                            .disabled(team.roleIsFull(role))
                    }
                }
                .disabled(team.isBusy)
            } header: {
                Text("Invites")
            } footer: {
                Text("An invite lasts 72 hours and works once. Partners and the coordinator need an account; family joining as viewers don't. The team can have two partners and one coordinator.")
            }
        }

        Section {
            Button("Leave the Team", role: .destructive) { confirmingLeave = true }
                .disabled(team.isBusy)
        } footer: {
            Text("The plan stays on this phone.")
        }
        .confirmationDialog("Leave the wedding team?", isPresented: $confirmingLeave, titleVisibility: .visible) {
            Button("Leave the Team", role: .destructive) { team.leave() }
        } message: {
            Text("This phone stops syncing with the team. The plan stays on it.")
        }
        .sheet(item: $showingInvite) { invite in
            InviteSheet(invite: invite, link: team.inviteLink(invite) ?? "")
        }
    }
}

/// Sync over Wi-Fi with the team's phones nearby, without the server (SRS R13.3).
private struct WifiSection: View {
    private let team = TeamManager.shared
    private var wifi: TeamWifiSync { team.wifi }

    var body: some View {
        Section {
            switch wifi.status {
            case .idle:
                startButton
            case .searching(let endsAt, let synced, _, let offline):
                if offline {
                    Text("The server couldn't be reached, so this phone is syncing over Wi-Fi.")
                }
                HStack {
                    ProgressView()
                    VStack(alignment: .leading) {
                        Text("Looking for your team on this Wi-Fi…")
                        Text(timerInterval: Date.now...max(endsAt, .now), countsDown: true)
                            .font(.footnote)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 8)
                }
                if !synced.isEmpty {
                    Text("Synced with \(synced.formatted(.list(type: .and))).")
                }
                Button("Stop", role: .cancel) { wifi.stop() }
            case .done(_, _, let updateNeeded, let movedEpoch, _):
                Text(wifi.status.summary ?? "")
                if movedEpoch {
                    Text("This phone got the team's new key, which it had missed.")
                }
                if updateNeeded {
                    Text("A phone in your team has a newer Wi-Fi sync. Update \(AppInfo.name) on both phones.")
                        .foregroundStyle(.red)
                }
                startButton
            case .failed(let message):
                Text(message).foregroundStyle(.red)
                startButton
            }
        } header: {
            Text("Wi-Fi")
        } footer: {
            Text("Syncs straight with the phones of your team on the same Wi-Fi, without the server, such as at a venue with no signal. Tap it on each phone; they look for each other for a minute.")
        }
    }

    private var startButton: some View {
        Button("Sync over Wi-Fi") { team.syncOverWifi() }
            .disabled(team.isBusy)
    }
}

/// One of this phone's invites: waiting, or a request to approve (SRS R11.2d).
private struct InviteRow: View {
    let invite: MyInvite
    let progress: GroupClient.InviteProgress
    let show: () -> Void
    private let team = TeamManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(invite.role.label) invite")
                    .bold()
                Spacer()
                Text("Until ") + Text(Date(timeIntervalSince1970: TimeInterval(invite.expiresAt) / 1000),
                                      format: .dateTime.weekday().hour().minute())
            }
            .font(.subheadline)
            switch progress {
            case let .requested(name, code):
                Text("**\(name.isEmpty ? "Someone" : name)** asked to join. Approve only if their phone shows this code:")
                Text(WaitingToJoinSection.spaced(code))
                    .font(.title2.monospacedDigit())
                HStack {
                    Button("Approve") { team.approve(invite.id) }
                        .buttonStyle(.borderedProminent)
                    Button("Decline", role: .destructive) { team.decline(invite.id) }
                        .buttonStyle(.bordered)
                }
                .disabled(team.isBusy)
            case .approved:
                Text("Approved. Finishing at the next sync.")
                    .foregroundStyle(.secondary)
            case .waiting, .gone:
                HStack {
                    Button("Show Link and QR Code", action: show)
                        .buttonStyle(.bordered)
                    Spacer()
                    Button("Cancel", role: .destructive) { team.cancelInvite(invite.id) }
                        .buttonStyle(.borderless)
                }
                .disabled(team.isBusy)
            }
        }
        .padding(.vertical, 4)
    }
}

/// An invite's link and QR code (SRS R11.2a, R11.2b).
private struct InviteSheet: View {
    let invite: MyInvite
    let link: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let image = QRCode.image(for: link) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("QR code of the invite")
                    }
                } footer: {
                    Text("Next to you? They scan this with \(AppInfo.name), from I Have an Invite on the Sharing screen.")
                }
                Section {
                    Text(link)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    ShareLink(item: link) {
                        Label("Share the Link", systemImage: "square.and.arrow.up")
                    }
                    Button("Copy the Link") { UIPasteboard.general.string = link }
                } footer: {
                    Text("Far away? Send them the link. The secret part after the “#” never reaches the server.")
                }
            }
            .navigationTitle("\(invite.role.label) Invite")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

/// This phone is no longer in its team (SRS R11.1g): it says why, and stops syncing.
private struct EndedTeamSection: View {
    let state: GroupState
    private let team = TeamManager.shared

    private var message: String {
        switch state.endReason {
        case .removed: "A partner removed this phone from the wedding team."
        case .gone: "A partner removed this phone from the wedding team, or the team's data was deleted from the server."
        case .signedOut: "This phone was signed out of its account, so it left the wedding team."
        case .syncEnded: "Syncing with the wedding team stopped after the wedding. To share again, a partner starts a new team."
        case .left, nil: "This phone left the wedding team."
        }
    }

    var body: some View {
        Section {
            Text(message)
            Text("It no longer syncs. The plan stays on this phone.")
                .foregroundStyle(.secondary)
            Button("OK") { team.leave() }
        } header: {
            Text("Wedding Team")
        }
    }
}

#Preview {
    NavigationStack {
        SharingScreen()
    }
}
