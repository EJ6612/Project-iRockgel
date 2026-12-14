//
//  OnboardingScreen.swift
//  Project iRockgel
//

import SwiftUI
import SwiftData

/// The pages after Welcome, in the order the user sees them.
private enum OnboardingStep: Hashable {
    case details
    case notifications
    /// "I have an invite": the link and the user's name (SRS R11.2c).
    case invite
    /// Waiting for the inviter to approve, comparing a code (SRS R11.2d).
    case waiting
    /// Signing in, or creating an account (SRS R12).
    case account
    /// Waiting for the team's plan from another phone (SRS R12.4b).
    case team
    /// Choosing one of the account's cloud backups (SRS R11.7c).
    case cloud
}

/// The setup form shown the first time the app opens (SRS R2.1).
///
/// Three pages, as on Android:
/// 1. Welcome.
/// 2. The couple's details: both names and the wedding date, all required
///    (SRS R2.1).
/// 3. Asking for notification access, used for event reminders (SRS R9.1).
///    Skipped when the user has already answered the system's question.
///
/// Nothing is saved until the end. Saving a complete profile is what ends
/// onboarding: `RootView` then shows the full app (test T-R2).
///
/// Instead of filling in the form, the Welcome page can restore a backup
/// (SRS R2.2, R10.2). The plan is restored straight away, and the backup's
/// names and wedding date fill in the form for the user to check.
///
/// Someone with an invite to a wedding team taps "I Have an Invite": they
/// paste the link and their name, agree to the team's server, and wait for
/// approval, comparing a code (SRS R11.2c, R11.2d). A partner or
/// coordinator signs in, or creates an account, first (SRS R12.1a). Once
/// approved, the team's sync fills in what it can; a coordinator or viewer
/// only gives their own name.
///
/// Someone with an account taps "Sign In to Your Account": their account's
/// team, if any, comes to this phone, and they wait for its plan (SRS
/// R12.4b). With no team, they're offered the account's cloud backups (SRS
/// R11.7c).
struct OnboardingScreen: View {
    @Environment(\.modelContext) private var modelContext
    @State private var path: [OnboardingStep] = OnboardingScreen.startingPath()
    @State private var profile = UserProfile.loadSaved()
    @State private var restorer = BackupRestorer()
    @State private var restoredMessage: String?

    @State private var inviteLink = ""
    /// Where the account page goes once signed in: back to the invite, or on.
    @State private var signInForInvite = false

    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    /// A join waiting for an answer, or one approved before the app closed, carries on.
    private static func startingPath() -> [OnboardingStep] {
        let teams = TeamManager.shared
        if teams.pendingJoin != nil { return [.waiting] }
        if let group = teams.group, !group.removed {
            return group.roster.isEmpty ? [.team] : [.details]
        }
        return []
    }

    /// Signed in, with the recovery code saved and no new password to choose.
    private var accountReady: Bool {
        accounts.account != nil && accounts.recoveryCode == nil && accounts.waitingCode == nil
            && !accounts.needsNewPassword && !accounts.isBusy
    }

    var body: some View {
        NavigationStack(path: $path) {
            WelcomePage(
                onGetStarted: { path.append(.details) },
                onRestore: { restorer.pickFile() },
                onInvite: { path.append(.invite) },
                onSignIn: {
                    signInForInvite = false
                    if accountReady {
                        afterSignIn()
                    } else {
                        path.append(.account)
                    }
                }
            )
            .disabled(restorer.isWorking)
            .overlay {
                if restorer.isWorking {
                    ProgressView()
                        .controlSize(.large)
                }
            }
            .navigationDestination(for: OnboardingStep.self) { step in
                switch step {
                case .details:
                    DetailsPage(profile: $profile, nameOnly: teams.isNameOnly, notice: restoredMessage) {
                        Task { await continueFromDetails() }
                    }
                case .notifications:
                    NotificationsPage(
                        onAllow: {
                            Task {
                                await NotificationAccess.requestIfUndecided()
                                finish()
                            }
                        },
                        onSkip: finish
                    )
                case .invite:
                    InvitePage(link: $inviteLink, name: $profile.partnerOneName) {
                        signInForInvite = true
                        if !accountReady { path.append(.account) }
                    }
                case .waiting:
                    WaitingPage {
                        Task {
                            await teams.cancelJoin()
                            path = []
                        }
                    }
                case .account:
                    AccountScreen(title: signInForInvite ? "Sign In to Join" : "Sign In")
                case .team:
                    TeamPlanPage(
                        onRestoreFromCloud: { path.append(.cloud) },
                        onEnterDetails: { path = [.details] }
                    )
                case .cloud:
                    CloudRestorePage(restorer: restorer) {
                        path = teams.group?.waitsForPlan == true ? [.team] : [.details]
                    }
                }
            }
        }
        .backupRestorer(restorer)
        .sharingMessages(problem: teams.problem, notice: teams.notice) { teams.dismissProblem() }
        .onAppear {
            restorer.onDecoded = { data in
                try BackupContents.restore(data, into: modelContext, restoreProfile: false)
                if let restored = BackupContents.profile(of: data) {
                    profile = restored
                }
                restoredMessage = "Your backup was restored. Check your details, then continue."
                if path.last != .details {
                    path = [.details]
                }
            }
        }
        // Signed in: back to the invite, or on to the account's team or cloud backups.
        .onChange(of: accountReady) { _, ready in
            guard ready, path.last == .account else { return }
            afterSignIn()
        }
        // Asked to join: wait for the answer. Approved: the team's sync fills
        // in what it can; the user checks the rest.
        .onChange(of: teams.pendingJoin != nil) { _, waiting in
            if waiting, path.last == .invite {
                path.append(.waiting)
            } else if !waiting, teams.group == nil, path.last == .waiting {
                // Declined, cancelled or expired: back to the link, with the problem shown.
                path = [.invite]
            }
        }
        .onChange(of: teams.group?.myId) { _, myId in
            guard myId != nil, let group = teams.group else { return }
            if group.waitsForPlan {
                if path.last != .team && path.last != .cloud { path = [.team] }
            } else if path.last == .waiting || path.last == .invite {
                takeTeamDetails()
            }
        }
        // The team's plan arrived: its names and the date fill in the form.
        .onChange(of: teams.group?.roster.isEmpty) { _, isEmpty in
            if isEmpty == false, path.last == .team {
                takeTeamDetails()
            }
        }
        // An invite link opened from a message or the server's invite page.
        .onChange(of: teams.incomingLink, initial: true) { _, link in
            guard let link, teams.pendingJoin == nil, teams.group == nil else { return }
            inviteLink = link
            teams.incomingLink = nil
            path = [.invite]
        }
    }

    /// Signed in: back to the invite, or on to the account's team or cloud backups.
    private func afterSignIn() {
        if signInForInvite {
            if path.last == .account { path.removeLast() }
        } else if teams.group != nil {
            path = [.team]
        } else {
            // No team: the plan can only come from a cloud backup, if there is one.
            path = [.cloud]
        }
    }

    /// Fills the form with what the team's sync saved (the partner's name,
    /// the wedding date), keeping what the user typed, then finishes if
    /// nothing is missing, or asks for the rest.
    private func takeTeamDetails() {
        Task {
            // The first sync brings the plan's details: wait for it, for a while.
            for _ in 0..<15 where (teams.group?.lastSyncAt ?? 0) == 0 {
                try? await Task.sleep(for: .seconds(1))
            }
            try? await Task.sleep(for: .seconds(1))
            let saved = UserProfile.loadSaved()
            if profile.partnerOneName.trimmed.isEmpty { profile.partnerOneName = saved.partnerOneName }
            if profile.partnerTwoName.trimmed.isEmpty { profile.partnerTwoName = saved.partnerTwoName }
            if profile.weddingDate == nil { profile.weddingDate = saved.weddingDate }
            if teams.isNameOnly && profile.isComplete(nameOnly: true) {
                finish()
            } else {
                path = [.details]
            }
        }
    }

    /// Shows the notifications page if the system hasn't asked yet;
    /// otherwise finishes.
    private func continueFromDetails() async {
        if await NotificationAccess.isUndecided() {
            // A quick double tap on Continue must not open the page twice.
            if path.last != .notifications {
                path.append(.notifications)
            }
        } else {
            finish()
        }
    }

    /// Saves the profile, which ends onboarding.
    private func finish() {
        profile.save()
    }
}

// MARK: - Pages

/// Page 1: what the app is for, and restoring a backup instead of setting
/// up (SRS R2.2).
private struct WelcomePage: View {
    let onGetStarted: () -> Void
    let onRestore: () -> Void
    let onInvite: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        OnboardingPage(
            systemImage: "heart.circle.fill",
            title: "Welcome to \(AppInfo.name)",
            message: "Plan your wedding in one place: your schedule, vendors and checklists. Share it with your partner and wedding team, if you like."
        ) {
            VStack(spacing: 8) {
                WideProminentButton("Get Started", action: onGetStarted)

                // SRS R11.2c: joining someone's wedding team.
                WideBorderedButton("I Have an Invite", action: onInvite)

                Button("Restore from a Backup", action: onRestore)
                    .controlSize(.large)

                // SRS R2.2, R12.4b: a partner or coordinator on a new phone.
                Button("Sign In to Your Account", action: onSignIn)
                    .controlSize(.large)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Page 2: the couple's details (SRS R2.1), with the same fields as
/// Edit Profile.
private struct DetailsPage: View {
    @Binding var profile: UserProfile
    /// A coordinator or viewer gives only their own name (SRS R11.2c).
    var nameOnly = false
    /// Shown at the top, e.g. after a backup was restored.
    var notice: String?
    let onContinue: () -> Void

    var body: some View {
        Form {
            Section {
                if let notice {
                    Label(notice, systemImage: "checkmark.circle")
                }
                Text("You can change these later on the Profile tab.")
                    .foregroundStyle(.secondary)
            }

            ProfileFormFields(profile: $profile, nameOnly: nameOnly)
        }
        .navigationTitle(nameOnly ? "About You" : "About Your Wedding")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if !profile.isComplete(nameOnly: nameOnly) {
                    Text(nameOnly ? "Your name is required." : "Both names and the wedding date are required.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                WideProminentButton("Continue", action: onContinue)
                    .disabled(!profile.isComplete(nameOnly: nameOnly))
            }
            .padding()
            .background(.bar)
        }
    }
}

/// "I have an invite": the link the user was sent and the name the inviter
/// sees (SRS R11.2c), with the team's server named first (SRS R14.5).
private struct InvitePage: View {
    @Binding var link: String
    @Binding var name: String
    /// A partner's or coordinator's invite needs an account first (SRS R12.1a).
    let onSignIn: () -> Void

    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    private var parsed: InviteLink? { InviteLink.parse(link) }

    private var needsAccount: Bool {
        guard let parsed else { return false }
        return accounts.account == nil && accounts.needsAccount(for: parsed)
    }

    var body: some View {
        Form {
            Section {
                Text("Paste the invite link you were sent. The person who invited you sees your name.")
                    .foregroundStyle(.secondary)
            }
            Section {
                TextField("Invite link", text: $link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                TextField("Your name", text: $name)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
                JoinConsent(link: link)
                if let account = accounts.account {
                    Text("You'll join as \(account.username).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Join a Wedding Team")
        .disabled(teams.isBusy)
        .safeAreaInset(edge: .bottom) {
            WideProminentButton(needsAccount ? "Continue" : "Agree and Ask to Join") {
                if needsAccount, let parsed {
                    accounts.useServer(of: parsed)
                    onSignIn()
                } else {
                    Task { await teams.startJoin(link, name: name) }
                }
            }
            .disabled(teams.isBusy || name.trimmed.isEmpty || parsed?.server == nil)
            .padding()
            .background(.bar)
        }
    }
}

/// Waiting for the inviter's approval, comparing the code (SRS R11.2d).
private struct WaitingPage: View {
    let onCancel: () -> Void

    private let teams = TeamManager.shared

    var body: some View {
        Form {
            Section {
                Text("Ask the person who invited you to approve you. Their phone shows a code: check it matches this one. If it doesn't, tap Cancel.")
                if let pending = teams.pendingJoin {
                    CodeText(code: pending.code)
                }
            }
        }
        .navigationTitle("Waiting for Approval")
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                WideProminentButton("Check Now") {
                    Task { await teams.checkJoin() }
                }
                .disabled(teams.isBusy)
                Button("Cancel", role: .destructive, action: onCancel)
                    .controlSize(.large)
            }
            .padding()
            .background(.bar)
        }
        // The answer is checked every few seconds while this page is open.
        .onAppear { teams.onTeamScreen(shown: true) }
        .onDisappear { teams.onTeamScreen(shown: false) }
    }
}

/// Waiting for the team's plan from another phone, after signing in (SRS
/// R12.4b), or restoring a cloud backup instead (SRS R11.7c).
private struct TeamPlanPage: View {
    let onRestoreFromCloud: () -> Void
    let onEnterDetails: () -> Void

    private let teams = TeamManager.shared
    @State private var askingStartAgain = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Waiting for your plan…")
                }
                Text(
                    "Your plan comes from your partner's phone, or another phone you're signed in on. It arrives "
                        + "once \(AppInfo.name) is open on one of them. If you turned on cloud backup, you can restore "
                        + "your latest backup instead."
                )
            }
            Section {
                Button("Restore a Cloud Backup", systemImage: "icloud.and.arrow.down", action: onRestoreFromCloud)
                // The old phone was the only one with the plan (SRS R12.4b).
                Button("No phone has the plan?") { askingStartAgain = true }
                    .disabled(teams.isBusy)
            }
        }
        .navigationTitle("Getting Your Plan")
        .navigationBarBackButtonHidden()
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                WideProminentButton("Check Now") {
                    Task { await teams.syncNow() }
                }
                .disabled(teams.isBusy)
                Button("Enter Details Myself", action: onEnterDetails)
                    .controlSize(.large)
            }
            .padding()
            .background(.bar)
        }
        .sheet(isPresented: $askingStartAgain) {
            StartAgainSheet(role: teams.group?.role ?? .partner)
        }
        // Asks for the plan every so often until it arrives.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                guard teams.group?.waitsForPlan == true else { return }
                if !teams.isBusy { await teams.syncInBackground() }
            }
        }
        // Left the team (a coordinator starting again): the details are asked for.
        .onChange(of: teams.group == nil) { _, gone in
            if gone { onEnterDetails() }
        }
    }
}

/// Choosing one of the account's cloud backups to bring the plan back on a
/// new phone (SRS R11.7c).
private struct CloudRestorePage: View {
    let restorer: BackupRestorer
    let onCarryOn: () -> Void

    @State private var choosing = false

    private var waitsForTeam: Bool { TeamManager.shared.group?.waitsForPlan == true }

    var body: some View {
        Form {
            Section {
                Text(
                    "Your account doesn't hold your plan itself. If cloud backup was on, on a phone signed in to "
                        + "your account, choose one of its backups to bring the plan back here."
                )
                Button("Choose a Cloud Backup", systemImage: "icloud.and.arrow.down") { choosing = true }
            }
        }
        .navigationTitle("Restore Your Plan")
        .navigationBarBackButtonHidden()
        .disabled(restorer.isWorking)
        .overlay {
            if restorer.isWorking {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(waitsForTeam ? "Back" : "Start Without a Backup", action: onCarryOn)
                .controlSize(.large)
                .padding()
        }
        .sheet(isPresented: $choosing) {
            CloudBackupPickerSheet { file, key in
                Task { await restorer.open(file: file, accountKey: key) }
            }
        }
    }
}

/// Page 3: asking for notification access (SRS R9.1).
private struct NotificationsPage: View {
    let onAllow: () -> Void
    let onSkip: () -> Void

    var body: some View {
        OnboardingPage(
            systemImage: "bell.badge.fill",
            title: "Stay on Schedule",
            message: "Allow notifications so the app can remind you before your events."
        ) {
            VStack(spacing: 8) {
                WideProminentButton("Allow Notifications", action: onAllow)

                Button("Not Now", action: onSkip)
                    .controlSize(.large)
            }
        }
    }
}

// MARK: - Shared layout

/// The layout the Welcome and Notifications pages share: a large symbol,
/// a title and a short explanation in the middle, and the buttons at the
/// bottom.
private struct OnboardingPage<Buttons: View>: View {
    let systemImage: String
    let title: String
    let message: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: systemImage)
                    .font(.system(size: 88))
                    .foregroundStyle(.tint)
                    .padding(.bottom, 8)
                    // Decorative: the title says what the page is about.
                    .accessibilityHidden(true)

                Text(title)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)

                Text(message)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .padding(.top, 96)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            buttons
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
        }
    }
}

/// A large, filled, full-width button for a page's main action.
private struct WideProminentButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
    }
}

/// A large, outlined, full-width button for a page's other main action.
private struct WideBorderedButton: View {
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }
}

#Preview {
    OnboardingScreen()
}
