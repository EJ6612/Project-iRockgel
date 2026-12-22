//
//  OnboardingScreen.swift
//  Project iRockgel
//

import SwiftUI
import UniformTypeIdentifiers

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
/// The Welcome page can also restore a backup (SRS R2.2, R10.2). Its plan
/// replaces everything, and its names and wedding date fill in the details
/// page, for the user to check before continuing.
struct OnboardingScreen: View {
    @Environment(\.modelContext) private var modelContext
    @State private var path: [OnboardingStep] = []
    @State private var profile = UserProfile.loadSaved()
    @State private var choosesBackup = false
    @State private var signsIn = false
    @State private var restoreFlow = RestoreFlow(
        restoreProfile: false,
        successMessage: "Your plans are back. Check your details, then continue."
    )

    var body: some View {
        NavigationStack(path: $path) {
            WelcomePage(
                isRestoring: restoreFlow.isWorking,
                onGetStarted: { path.append(.details) },
                onRestore: { choosesBackup = true },
                onSignIn: { signsIn = true }
            )
            .navigationDestination(for: OnboardingStep.self) { step in
                switch step {
                case .details:
                    DetailsPage(profile: $profile) {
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
        .fileImporter(isPresented: $choosesBackup, allowedContentTypes: [.zip, .data]) { result in
            guard case .success(let url) = result else { return }
            Task { await restoreFlow.open(url, into: modelContext) }
        }
        .restoreFlowAlerts(restoreFlow)
        // SRS R2.2: sign in to an account during setup (SRS R12). Wedding
        // teams, which would bring the plan back, come in a later update, so
        // setup then carries on as usual.
        .sheet(isPresented: $signsIn) {
            NavigationStack {
                AccountScreen()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { signsIn = false }
                        }
                    }
            }
        }
        .onAppear {
            restoreFlow.onRestored = { contents in
                if let restored = BackupStore.profile(of: contents) {
                    profile = restored
                }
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

/// Page 1: what the app is for, and restoring a backup or signing in
/// instead of starting afresh (SRS R2.2).
private struct WelcomePage: View {
    let isRestoring: Bool
    let onGetStarted: () -> Void
    let onRestore: () -> Void
    let onSignIn: () -> Void

    var body: some View {
        OnboardingPage(
            systemImage: "heart.circle.fill",
            title: "Welcome to \(AppInfo.name)",
            message: "Plan your wedding in one place: your schedule, vendors and checklists. Everything stays on this iPhone."
        ) {
            VStack(spacing: 8) {
                WideProminentButton("Get Started", action: onGetStarted)

                Button(action: onRestore) {
                    if isRestoring {
                        ProgressView()
                    } else {
                        Text("Restore from Backup")
                    }
                }
                .controlSize(.large)
                .disabled(isRestoring)

                Button("Sign In", action: onSignIn)
                    .controlSize(.large)
                    .disabled(isRestoring)
            }
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Page 2: the couple's details (SRS R2.1), with the same fields as
/// Edit Profile.
private struct DetailsPage: View {
    @Binding var profile: UserProfile
    let onContinue: () -> Void

    var body: some View {
        Form {
            Section {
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
