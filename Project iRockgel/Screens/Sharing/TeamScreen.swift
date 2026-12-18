//
//  TeamScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// Sharing the plan with the wedding team through the Rockgel server (SRS
/// R11): start a team or join one with an invite link, invite people, and
/// approve them after comparing a 6-digit code. Syncing is here too.
struct TeamScreen: View {
    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    @State private var showingAccount = false

    var body: some View {
        Form {
            if teams.isBusy {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Working…")
                    }
                }
            }
            if let group = teams.group {
                InGroupSections(group: group)
            } else if let pending = teams.pendingJoin {
                WaitingToJoinSection(pending: pending)
            } else {
                NotInGroupSections(onOpenAccount: { showingAccount = true })
            }
        }
        .navigationTitle("Wedding Team")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showingAccount) {
            AccountScreen()
        }
        // While open, the screen checks for join requests and answers.
        .onAppear { teams.onTeamScreen(shown: true) }
        .onDisappear { teams.onTeamScreen(shown: false) }
        .sharingMessages(problem: teams.problem, notice: teams.notice) { teams.dismissProblem() }
    }
}

// MARK: - Not in a team

private struct NotInGroupSections: View {
    let onOpenAccount: () -> Void

    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    @State private var link = ""
    @State private var askingToStart = false

    var body: some View {
        Section {
            Text("Share your wedding plan with your partner and your wedding team. Everyone's changes reach everyone else's phone.")
        }

        Section {
            TextField("Invite link", text: $link)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            JoinConsent(link: link)
            if let parsed = InviteLink.parse(link), parsed.server != nil, accounts.account == nil, accounts.needsAccount(for: parsed) {
                // A partner or coordinator joins with their account (SRS R12.1a).
                Text("You're invited as \(parsed.role.name). Sign in or create an account first, so the plan syncs to all your devices.")
                Button("Sign In or Create an Account") {
                    accounts.useServer(of: parsed)
                    onOpenAccount()
                }
            } else {
                Button("Agree and Ask to Join") {
                    Task { await teams.startJoin(link) }
                }
                .disabled(teams.isBusy || InviteLink.parse(link)?.server == nil)
            }
        } header: {
            Text("Join a Wedding Team")
        } footer: {
            Text("Paste the invite link someone sent you, or open the link on this phone.")
        }

        Section {
            Text("For the couple: start a team, then invite your partner, coordinator and viewers.")
            if let account = accounts.account {
                Text("You'll start it as \(account.username), on \(serverName(account.server)).")
                    .foregroundStyle(.secondary)
                Button("Start a Team") { askingToStart = true }
                    .disabled(teams.isBusy)
            } else {
                Text("Starting a team needs an account, so the plan syncs to all your devices.")
                    .foregroundStyle(.secondary)
                Button("Sign In or Create an Account", action: onOpenAccount)
            }
        } header: {
            Text("Start a Wedding Team")
        }
        .alert("Start a Wedding Team", isPresented: $askingToStart) {
            Button("Agree and Start") { Task { await teams.createGroup() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            // Wi-Fi-only teams (SRS R13) come in a later update, as on Android.
            Text(
                "The team's phones sync online, through \(serverName(accounts.account?.server)). "
                    + "Your plan is encrypted on this phone first: the server only passes on and briefly keeps "
                    + "data it can't read. It does see when your team's phones connect."
            )
        }
        .onAppear(perform: takeIncomingLink)
        .onChange(of: teams.incomingLink) { takeIncomingLink() }
    }

    // A link opened from a message or the invite page fills the box.
    private func takeIncomingLink() {
        guard let incoming = teams.incomingLink else { return }
        link = incoming
        teams.incomingLink = nil
    }
}

/// What joining with `link` means, shown before connecting: which server the
/// team syncs through (SRS R14.5, R11.11c), or why the link can't be used.
struct JoinConsent: View {
    let link: String

    var body: some View {
        if !link.trimmingCharacters(in: .whitespaces).isEmpty {
            if let parsed = InviteLink.parse(link) {
                if let server = parsed.server {
                    Text(
                        "This team syncs through \(serverName(server)). Your plan is encrypted on this phone first: "
                            + "the server only passes on and briefly keeps data it can't read. It does see when your "
                            + "team's phones connect."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                } else {
                    Text("Joining a Wi-Fi-only team comes in a later update of Rockgel.")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else {
                Text("That isn't a Rockgel invite link. Copy the whole link and try again.")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

// MARK: - Joining

struct WaitingToJoinSection: View {
    let pending: PendingJoin

    private let teams = TeamManager.shared

    var body: some View {
        Section {
            Text("The person who invited you needs to approve you. Check that their phone shows this code:")
            CodeText(code: pending.code)
            Text("If the codes don't match, don't let them approve: tap Cancel and ask for a new invite.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("Cancel", role: .destructive) {
                Task { await teams.cancelJoin() }
            }
        } header: {
            Text("Waiting for Approval")
        }
    }
}

// MARK: - In a team

private struct InGroupSections: View {
    let group: GroupState

    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    @State private var choosingRole = false
    @State private var confirmingLeave = false
    @State private var removing: Member?
    @State private var askingStartAgain = false

    var body: some View {
        if group.removed {
            endedSection
        } else if group.roster.isEmpty && group.accountId != nil {
            waitingForPlanSection
        } else {
            teamSections
        }
    }

    // This phone was removed, or its team was deleted: it no longer syncs.
    private var endedSection: some View {
        Section {
            Text(group.endReason == .signedOut ? "This phone was signed out" : "You're no longer in this wedding team")
                .font(.headline)
            Text(endedText + " The plan as it was stays on this phone.")
            Button("OK") { Task { await teams.leaveGroup() } }
                .disabled(teams.isBusy)
        }
    }

    private var endedText: String {
        switch group.endReason {
        case .signedOut:
            "Your account was signed out on this phone, from another device or the web portal, so it no longer syncs. Sign in again to carry on."
        case .gone:
            "A partner removed you from the team, or the team was deleted from the server, so this phone no longer syncs."
        default:
            "A partner removed you from the team, so this phone no longer syncs."
        }
    }

    // Signed in on this phone, and the team's plan hasn't come from another phone yet.
    private var waitingForPlanSection: some View {
        Section {
            Text("Waiting for your wedding plan")
                .font(.headline)
            Text(
                "Your plan comes from your team's cloud on the server, once a phone that has it has synced: your "
                    + "partner's, or another phone you're signed in on. It arrives once Rockgel is open on one of them."
            )
            Button("Check Now") { Task { await teams.syncNow() } }
                .disabled(teams.isBusy)
            Button("No phone has the plan?") { askingStartAgain = true }
                .disabled(teams.isBusy)
        }
        .sheet(isPresented: $askingStartAgain) {
            StartAgainSheet(role: group.role)
        }
    }

    @ViewBuilder
    private var teamSections: some View {
        Section {
            Text("You're the \(group.role.name.lowercased())")
                .font(.headline)
            if let server = group.group.server {
                Text("Syncs through \(serverName(server))")
            }
            if group.accountId != nil, let account = accounts.account {
                Text("Signed in as \(account.username)")
                    .foregroundStyle(.secondary)
            }
            if !group.role.canEdit {
                Text("As a viewer, you can see the plan but not change it.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }

        OnlineSyncSection(group: group)
        WifiSyncSection(waiting: group.roster.isEmpty)

        Section("People") {
            ForEach(group.roster.sorted { $0.role.sortOrder < $1.role.sortOrder }) { member in
                memberRow(member)
            }
        }

        if group.role == .partner {
            Section("Invites") {
                let now = currentMillis()
                ForEach(group.myInvites.filter { $0.expiresAt > now || $0.member != nil }) { invite in
                    InviteRow(invite: invite, progress: teams.invites[invite.id])
                }
                Button {
                    choosingRole = true
                } label: {
                    Label("Invite Someone", systemImage: "person.badge.plus")
                }
                .disabled(teams.isBusy)
            }
            .confirmationDialog("Invite as", isPresented: $choosingRole, titleVisibility: .visible) {
                ForEach([Role.partner, .coordinator, .viewer], id: \.self) { role in
                    Button(role.name) { Task { await teams.createInvite(role) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text([Role.partner, .coordinator, .viewer].map { "\($0.name): \($0.inviteDetail)" }.joined(separator: "\n"))
            }
        }

        Section {
            Button("Leave the Team", role: .destructive) { confirmingLeave = true }
                .disabled(teams.isBusy)
        }
        .alert("Leave the team?", isPresented: $confirmingLeave) {
            Button("Leave", role: .destructive) { Task { await teams.leaveGroup() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This phone stops syncing with the team. The plan as it is stays on this phone. \(leaveConsequence)")
        }
        .alert(
            "Remove \(removing?.name ?? "them")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            presenting: removing
        ) { member in
            Button("Remove", role: .destructive) { Task { await teams.removeMember(member.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text(
                "Their phone stops syncing and can't see any later changes. What it already has stays on it. "
                    + "Everyone else's phone moves to a new key, which can take a few moments."
            )
        }
    }

    private func memberRow(_ member: Member) -> some View {
        let isMe = member.id == group.myId
        let hasLeft = group.left.contains(member.id)
        return HStack {
            Image(systemName: "person.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(isMe ? "\(member.name) (you)" : member.name)
                Text(hasLeft ? "\(member.role.name) · left the team" : member.role.name)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // SRS R11.6f: a partner removes anyone else, e.g. a lost phone, or a viewer who left.
            if group.role == .partner && !isMe && member.role != .vendor {
                Button("Remove") { removing = member }
                    .buttonStyle(.borderless)
                    .disabled(teams.isBusy)
            }
        }
    }

    private var leaveConsequence: String {
        let otherPartners = group.roster.filter { $0.role == .partner && $0.id != group.myId }.count
        if group.roster.count <= 1 { return "You're the only one in the team, so the team ends." }
        if !group.role.canEdit { return "A partner will then remove you from the team's list." }
        if group.role == .partner && otherPartners == 0 {
            return "You're the only partner: after you leave, nobody can invite or remove people."
        }
        return "The others are told, and a partner's phone removes you from the team."
    }
}

/// Syncing with the team now, and how the last sync went (SRS R11.4).
private struct OnlineSyncSection: View {
    let group: GroupState

    private let teams = TeamManager.shared

    var body: some View {
        Section {
            Text(lastSyncedText)
                .foregroundStyle(.secondary)
            if teams.isBusy {
                Text("Syncing…")
            } else if teams.problem == nil, let changes = teams.lastSyncChanges {
                Text(
                    changes == 0 ? "Sync complete. You're up to date."
                        : changes == 1 ? "Sync complete. 1 change received."
                        : "Sync complete. \(changes) changes received."
                )
            }
            Button {
                Task { await teams.syncNow() }
            } label: {
                Label("Sync Now", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(teams.isBusy)
        } header: {
            Text("Sync")
        } footer: {
            Text("The plan syncs whenever Rockgel opens, and every few minutes on the wedding day.")
        }
    }

    private var lastSyncedText: String {
        guard group.lastSyncAt > 0 else { return "Not synced yet." }
        let date = Date(timeIntervalSince1970: Double(group.lastSyncAt) / 1000)
        return "Last synced \(date.formatted(date: .abbreviated, time: .shortened))."
    }
}

/// Wi-Fi sync with the team's phones nearby, with no server and no pairing
/// (SRS R13), e.g. at a venue with no signal.
private struct WifiSyncSection: View {
    let waiting: Bool

    private let teams = TeamManager.shared

    var body: some View {
        Section {
            switch teams.wifiStatus {
            case .searching(_, let synced, _, let offline):
                if offline {
                    Text("Couldn't reach the server, so this phone is syncing with your team's phones on this Wi-Fi.")
                }
                HStack(spacing: 12) {
                    ProgressView()
                    Text(
                        synced.isEmpty ? "Looking for your team's phones on this Wi-Fi…"
                            : "Synced with \(namesList(synced)). Looking for the others…"
                    )
                }
                Button("Stop") { teams.stopWifiSync() }
            case .done(let synced, let applied, let updateNeeded, let movedEpoch, let offline):
                Text(doneText(synced: synced, applied: applied, updateNeeded: updateNeeded, movedEpoch: movedEpoch, offline: offline))
                    .foregroundStyle(synced.isEmpty && !movedEpoch ? Color.red : Color.primary)
                if !synced.isEmpty && updateNeeded {
                    Text("A phone in your team has a newer version of Rockgel. Update Rockgel on both phones.")
                        .foregroundStyle(.red)
                }
                Button("OK") { teams.dismissWifiResult() }
            case .failed(let message):
                Text(message)
                    .foregroundStyle(.red)
                Button("OK") { teams.dismissWifiResult() }
            case .idle:
                EmptyView()
            }
            Button {
                teams.syncOverWifi()
            } label: {
                Label("Sync over Wi-Fi", systemImage: "wifi")
            }
            .disabled(isSearching || waiting)
        } header: {
            Text("Over Local Wi-Fi")
        } footer: {
            Text(
                "Your team's phones on the same Wi-Fi sync straight with each other, encrypted, with no server and "
                    + "no pairing, e.g. at a venue with no signal. Tap Sync over Wi-Fi on each phone at about the same "
                    + "time. When the server can't be reached, Sync Now does this by itself."
            )
        }
    }

    private var isSearching: Bool {
        if case .searching = teams.wifiStatus { return true }
        return false
    }

    private func doneText(synced: [String], applied: Int, updateNeeded: Bool, movedEpoch: Bool, offline: Bool) -> String {
        if !synced.isEmpty {
            let changes = applied == 0 ? "You're up to date." : applied == 1 ? "1 change received." : "\(applied) changes received."
            return "Synced with \(namesList(synced)) over Wi-Fi. " + changes
        }
        if updateNeeded { return "A phone in your team has a newer version of Rockgel. Update Rockgel on both phones." }
        if movedEpoch { return "This phone got your team's new key. Tap Sync over Wi-Fi again to sync." }
        if offline { return "Couldn't reach the server, and no phones from your team were found on this Wi-Fi." }
        return "No phones from your team were found. Check that they're on the same Wi-Fi and tap Sync over Wi-Fi on them too."
    }
}

/// "Sam", "Sam and Alex", "Sam, Alex and Jo".
private func namesList(_ names: [String]) -> String {
    switch names.count {
    case 0: ""
    case 1: names[0]
    default: names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
    }
}

/// One of this phone's invites: its link to share, or a request to approve
/// after comparing the code (SRS R11.2d).
private struct InviteRow: View {
    let invite: MyInvite
    let progress: GroupClient.InviteProgress?

    private let teams = TeamManager.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Invite: \(invite.role.name)")
                .font(.subheadline.weight(.semibold))
            if invite.member != nil || progress == .approved {
                Text("Approved. Finishing at the next sync…")
            } else if case .requested(let name, let code) = progress {
                Text("\(name) asks to join as \(invite.role.name.lowercased()).")
                Text("Approve only if their phone shows this code:")
                CodeText(code: code)
                HStack {
                    Button("Codes Match: Approve") { Task { await teams.approve(invite.id) } }
                        .buttonStyle(.borderedProminent)
                    Button("Decline") { Task { await teams.decline(invite.id) } }
                        .buttonStyle(.bordered)
                }
                .disabled(teams.isBusy)
            } else {
                Text("Send this link to the person you're inviting. It works once and expires \(expiryText).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if let link = teams.inviteLink(invite.id) {
                    HStack {
                        ShareLink(item: link) { Text("Share") }
                            .buttonStyle(.borderedProminent)
                        Button("Copy") { UIPasteboard.general.string = link }
                            .buttonStyle(.bordered)
                        Spacer()
                        Button("Cancel Invite", role: .destructive) { Task { await teams.cancelInvite(invite.id) } }
                            .buttonStyle(.borderless)
                            .disabled(teams.isBusy)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var expiryText: String {
        Date(timeIntervalSince1970: Double(invite.expiresAt) / 1000).formatted(date: .abbreviated, time: .shortened)
    }
}

/// Asks before giving up on a team whose plan no phone has (SRS R12.4b). The
/// plan only ever lived on the team's phones, so it can't be brought back: a
/// partner gets a new team on this phone and invites the others again; a
/// coordinator asks the couple for a new invite.
struct StartAgainSheet: View {
    let role: Role

    @Environment(\.dismiss) private var dismiss
    @State private var loaded = false
    @State private var others: [String]?

    private var partner: Bool { role == .partner }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if !loaded {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Checking who else is in your team…")
                        }
                    } else if let others {
                        if others.isEmpty {
                            Text("Nobody else is in this team, so its plan was only on your old phone, and can't be brought back.")
                        } else {
                            Text(
                                "Also in this team: \(others.joined(separator: ", ")). If one of their phones still has "
                                    + "the plan, open Rockgel on it instead, and the plan arrives here."
                            )
                        }
                        Text(explanation(nobodyElse: others.isEmpty))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Couldn't reach the server. Check your connection and try again.")
                    }
                }
                Section {
                    Button(partner ? "Start Again" : "Leave", role: .destructive) {
                        dismiss()
                        Task { await TeamManager.shared.startTeamAgain() }
                    }
                    .disabled(!loaded || others == nil)
                }
            }
            .navigationTitle(partner ? "Start the Team Again?" : "Leave This Team?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task {
                others = await TeamManager.shared.othersInWaitingTeam()
                loaded = true
            }
        }
    }

    private func explanation(nobodyElse: Bool) -> String {
        guard partner else { return "This phone leaves the team. Ask the couple for a new invite." }
        return "Starting again gives you a new team on this phone, with the plan as it is on this phone: restore a "
            + "backup file first if you have one. "
            + (nobodyElse ? "The old one is deleted from the server."
                : "Invite the others to it. Anyone who still has the old team can remove you from it.")
    }
}
