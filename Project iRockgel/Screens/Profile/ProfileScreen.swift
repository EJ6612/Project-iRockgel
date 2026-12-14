//
//  ProfileScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Profile section (SRS R2.5–R2.7): the couple's details, the app theme,
/// the wedding team and account (SRS R11, R12), Backup & Restore, the About
/// section and the diagnostics email.
struct ProfileScreen: View {
    // Read straight from saved settings, so this screen updates as soon as
    // the Edit Profile screen saves.
    @AppStorage(StorageKeys.partnerOneName) private var partnerOneName = ""
    @AppStorage(StorageKeys.partnerTwoName) private var partnerTwoName = ""
    @AppStorage(StorageKeys.weddingDate) private var weddingDateText = ""
    @AppStorage(StorageKeys.themeMode) private var themeMode: ThemeMode = .system

    @State private var isEditingProfile = false
    @State private var isShowingTeam = false

    private let teams = TeamManager.shared
    private let accounts = AccountManager.shared

    /// For a coordinator or viewer, the couple's names from the team.
    private var teamCouple: String? {
        guard let group = teams.group, !group.removed, group.role != .partner else { return nil }
        let names = group.roster.filter { $0.role == .partner }.map(\.name)
        return names.isEmpty ? nil : names.joined(separator: " & ")
    }

    private var profile: UserProfile {
        UserProfile(
            partnerOneName: partnerOneName,
            partnerTwoName: partnerTwoName,
            weddingDate: DayText.date(from: weddingDateText)
        )
    }

    var body: some View {
        NavigationStack {
            List {
                // SRS R2.5: the couple's basic information. Tapping it opens
                // the editor.
                Section("Your Wedding") {
                    Button {
                        isEditingProfile = true
                    } label: {
                        WeddingInfoRow(profile: profile, teamCouple: teamCouple)
                    }
                    .accessibilityHint("Edit your names and wedding date")
                }

                // SRS R2.5d: the app theme. The choice is saved and applied
                // straight away.
                Section("Appearance") {
                    Picker("Theme", selection: $themeMode) {
                        ForEach(ThemeMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                // SRS R2.7: the wedding team (SRS R11), the account (SRS R12)
                // and Backup & Restore (SRS R10, R11.7).
                Section("Sharing & Your Data") {
                    NavigationLink {
                        TeamScreen()
                    } label: {
                        Label {
                            SubtitledText(
                                title: "Wedding Team",
                                subtitle: "Share your plan with your partner and team online"
                            )
                        } icon: {
                            Image(systemName: "person.3")
                        }
                    }
                    NavigationLink {
                        AccountScreen()
                    } label: {
                        Label {
                            SubtitledText(
                                title: "Account",
                                subtitle: accounts.account.map { "Signed in as \($0.username)" }
                                    ?? "Sign in to sync as the couple or a coordinator"
                            )
                        } icon: {
                            Image(systemName: "person.crop.circle")
                        }
                    }
                    NavigationLink {
                        BackupScreen()
                    } label: {
                        Label {
                            SubtitledText(
                                title: "Backup & Restore",
                                subtitle: accounts.account == nil
                                    ? "Save everything to a file, or restore one"
                                    : "Back up to a file or the cloud, or restore one"
                            )
                        } icon: {
                            Image(systemName: "externaldrive")
                        }
                    }
                }

                // SRS R2.6: About.
                Section("About") {
                    LabeledContent("App Name", value: AppInfo.name)            // SRS R2.6b
                    LabeledContent("Version", value: AppInfo.version)          // SRS R2.6c
                    LabeledContent("Developer", value: AppInfo.developerName)  // SRS R2.6a

                    // SRS R2.6d: the repository, opened in Safari.
                    ExternalLinkRow(
                        title: "Source Code",
                        subtitle: "View the project on GitHub",
                        destination: AppInfo.repositoryURL
                    )
                    ExternalLinkRow(
                        title: "Privacy Policy",
                        destination: AppInfo.privacyPolicyURL
                    )

                    // SRS R2.6e: the list of libraries, a screen inside the app.
                    NavigationLink {
                        OpenSourceLibrariesScreen()
                    } label: {
                        SubtitledText(
                            title: "Open-Source Libraries",
                            subtitle: "Libraries used to build this app"
                        )
                    }
                }

                // SRS R14.7: the troubleshooting email.
                Section("Support") {
                    NavigationLink {
                        DiagnosticsScreen()
                    } label: {
                        Label {
                            SubtitledText(
                                title: "Send Diagnostics",
                                subtitle: "Email the developer about a problem"
                            )
                        } icon: {
                            Image(systemName: "ladybug")
                        }
                    }
                }
            }
            .navigationTitle("Profile")
            .navigationDestination(isPresented: $isShowingTeam) {
                TeamScreen()
            }
            // An invite link opened from outside the app.
            .onChange(of: teams.incomingLink, initial: true) { _, link in
                if link != nil { isShowingTeam = true }
            }
            .sheet(isPresented: $isEditingProfile) {
                ProfileEditScreen()
            }
        }
    }
}

/// The partners' names and the wedding date, or a prompt to add them.
private struct WeddingInfoRow: View {
    let profile: UserProfile
    /// For a coordinator or viewer, the couple's names from the team.
    var teamCouple: String?

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                let names = teamCouple ?? profile.coupleNames

                if names.isEmpty && profile.weddingDate == nil {
                    Text("Tap to add your names and wedding date.")
                        .foregroundStyle(.secondary)
                } else {
                    if !names.isEmpty {
                        Text(names)
                            .font(.title2.weight(.semibold))
                    }
                    if teamCouple != nil && !profile.partnerOneName.trimmed.isEmpty {
                        Text("You: \(profile.partnerOneName.trimmed)")
                            .foregroundStyle(.secondary)
                    }

                    if let weddingDate = profile.weddingDate {
                        Text(DayText.displayText(for: weddingDate))
                    } else {
                        Text("No wedding date set")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .foregroundStyle(.primary)

            Spacer()

            Text("Edit")
                .foregroundStyle(.tint)
        }
        .padding(.vertical, 4)
        // Read as one item by VoiceOver (SRS R15.3).
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    ProfileScreen()
}
