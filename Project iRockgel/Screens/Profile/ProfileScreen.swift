//
//  ProfileScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Profile section (SRS 6): the couple's details, the app theme, the
/// About section and the diagnostics email.
struct ProfileScreen: View {
    // Read straight from saved settings, so this screen updates as soon as
    // the Edit Profile screen saves.
    @AppStorage(StorageKeys.partnerOneName) private var partnerOneName = ""
    @AppStorage(StorageKeys.partnerTwoName) private var partnerTwoName = ""
    @AppStorage(StorageKeys.weddingDate) private var weddingDateText = ""
    @AppStorage(StorageKeys.themeMode) private var themeMode: ThemeMode = .system

    @State private var isEditingProfile = false

    private var profile: UserProfile {
        UserProfile(
            partnerOneName: partnerOneName,
            partnerTwoName: partnerTwoName,
            weddingDate: WeddingDateText.date(from: weddingDateText)
        )
    }

    var body: some View {
        NavigationStack {
            List {
                // SRS 6.1: the couple's basic information. Tapping it opens
                // the editor.
                Section("Your Wedding") {
                    Button {
                        isEditingProfile = true
                    } label: {
                        WeddingInfoRow(profile: profile)
                    }
                    .accessibilityHint("Edit your names and wedding date")
                }

                // SRS 6.2.1: the app theme. The choice is saved and applied
                // straight away.
                Section("Appearance") {
                    Picker("Theme", selection: $themeMode) {
                        ForEach(ThemeMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                // SRS 6.3: About.
                Section("About") {
                    LabeledContent("App Name", value: AppInfo.name)        // 6.3.2
                    LabeledContent("Version", value: AppInfo.version)      // 6.3.3
                    LabeledContent("Developer", value: AppInfo.developerName) // 6.3.1

                    // 6.3.4: the repository, opened in Safari.
                    ExternalLinkRow(
                        title: "Source Code",
                        subtitle: "View the project on GitHub",
                        destination: AppInfo.repositoryURL
                    )
                    ExternalLinkRow(
                        title: "Privacy Policy",
                        subtitle: nil,
                        destination: AppInfo.privacyPolicyURL
                    )

                    // 6.3.5: the list of libraries, a screen inside the app.
                    NavigationLink {
                        OpenSourceLibrariesScreen()
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Open-Source Libraries")
                            Text("Libraries used to build this app")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // SRS 8.2.2.1: the troubleshooting email.
                Section("Support") {
                    NavigationLink {
                        DiagnosticsScreen()
                    } label: {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Send Diagnostics")
                                Text("Email the developer about a problem")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "ladybug")
                        }
                    }
                }
            }
            .navigationTitle("Profile")
            .sheet(isPresented: $isEditingProfile) {
                ProfileEditScreen()
            }
        }
    }
}

/// The partners' names and the wedding date, or a prompt to add them.
private struct WeddingInfoRow: View {
    let profile: UserProfile

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                let names = profile.coupleNames

                if names.isEmpty && profile.weddingDate == nil {
                    Text("Tap to add your names and wedding date.")
                        .foregroundStyle(.secondary)
                } else {
                    if !names.isEmpty {
                        Text(names)
                            .font(.title2.weight(.semibold))
                    }

                    if let weddingDate = profile.weddingDate {
                        Text(WeddingDateText.displayText(for: weddingDate))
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
        // Read as one item by VoiceOver (SRS 8.4.1).
        .accessibilityElement(children: .combine)
    }
}

/// A row that opens a web page in Safari, marked with an arrow icon.
private struct ExternalLinkRow: View {
    let title: String
    let subtitle: String?
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if let subtitle {
                        Text(subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                // Decorative: VoiceOver already announces a link.
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview {
    ProfileScreen()
}
