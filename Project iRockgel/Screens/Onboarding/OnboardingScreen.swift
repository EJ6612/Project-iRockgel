//
//  OnboardingScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The pages after Welcome, in the order the user sees them.
private enum OnboardingStep: Hashable {
    case details
    case notifications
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
struct OnboardingScreen: View {
    @Environment(\.modelContext) private var modelContext
    @State private var path: [OnboardingStep] = []
    @State private var profile = UserProfile.loadSaved()
    @State private var restorer = BackupRestorer()
    @State private var restoredMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            WelcomePage(
                onGetStarted: { path.append(.details) },
                onRestore: { restorer.pickFile() }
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
                    DetailsPage(profile: $profile, notice: restoredMessage) {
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
                }
            }
        }
        .backupRestorer(restorer)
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

    var body: some View {
        OnboardingPage(
            systemImage: "heart.circle.fill",
            title: "Welcome to \(AppInfo.name)",
            message: "Plan your wedding in one place: your schedule, vendors and checklists. Everything stays on this iPhone."
        ) {
            VStack(spacing: 8) {
                WideProminentButton("Get Started", action: onGetStarted)

                Button("Restore from a Backup", action: onRestore)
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

            ProfileFormFields(profile: $profile)
        }
        .navigationTitle("About Your Wedding")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if !profile.isComplete {
                    Text("Both names and the wedding date are required.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                WideProminentButton("Continue", action: onContinue)
                    .disabled(!profile.isComplete)
            }
            .padding()
            .background(.bar)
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

#Preview {
    OnboardingScreen()
}
