//
//  ProfileEditScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The sheet for editing the couple's basic information (SRS 6.1): both
/// partners' names and the wedding date.
///
/// All three are required, as in onboarding (SRS 5.2). Nothing is saved
/// until the user taps Save, and cancelling with unsaved changes asks first.
struct ProfileEditScreen: View {
    @Environment(\.dismiss) private var dismiss

    /// The profile as saved when the sheet opened, to spot unsaved changes.
    @State private var savedProfile: UserProfile
    /// The profile being edited.
    @State private var profile: UserProfile

    init() {
        let saved = UserProfile.loadSaved()
        _savedProfile = State(initialValue: saved)
        _profile = State(initialValue: saved)
    }

    private var hasUnsavedChanges: Bool {
        profile != savedProfile
    }

    var body: some View {
        NavigationStack {
            Form {
                ProfileFormFields(profile: $profile)

                if !profile.isComplete {
                    Section {
                        Text("Both names and the wedding date are required.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .editorToolbar(
                hasUnsavedChanges: hasUnsavedChanges,
                canSave: profile.isComplete,
                discardMessage: "Your changes to your profile will not be saved."
            ) {
                profile.save()
                dismiss()
            }
        }
    }
}

#Preview {
    ProfileEditScreen()
}
