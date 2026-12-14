//
//  ProfileFormFields.swift
//  Project iRockgel
//

import Foundation
import SwiftUI

/// The couple's basic information as form sections: both partners' names
/// and the wedding date.
///
/// Shared by the Edit Profile screen (SRS R2.5) and, later, onboarding
/// (SRS R2.1), so both ask for the same things in the same way. Place it
/// inside a `Form`.
struct ProfileFormFields: View {
    @Binding var profile: UserProfile
    /// Only "Your name", for a coordinator or viewer in a wedding team: the
    /// couple's names and the date are the team's (SRS R11.2c).
    var nameOnly = false
    /// True while the partner's name comes from their phone in the team.
    var partnerNameLocked = false

    var body: some View {
        if nameOnly {
            Section {
                TextField("Your name", text: $profile.partnerOneName)
                    .textContentType(.name)
                    .textInputAutocapitalization(.words)
            } header: {
                Text("Your Name")
            } footer: {
                Text("The team sees the name you joined with.")
            }
        } else {
            namesAndDate
        }
    }

    @ViewBuilder
    private var namesAndDate: some View {
        // SRS R2.1 and R2.5a–b.
        Section {
            TextField("Partner #1 name", text: $profile.partnerOneName)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
            TextField("Partner #2 name", text: $profile.partnerTwoName)
                .textContentType(.name)
                .textInputAutocapitalization(.words)
                .disabled(partnerNameLocked)
        } header: {
            Text("Names")
        } footer: {
            if partnerNameLocked {
                Text("Your partner's name is the one they set on their own phone.")
            }
        }

        // SRS R2.1, R2.5c and R4.11: the wedding day.
        Section("Wedding Date") {
            if let weddingDate = profile.weddingDate {
                DatePicker(
                    "Wedding date",
                    selection: Binding(
                        get: { weddingDate },
                        set: { profile.weddingDate = Calendar.current.startOfDay(for: $0) }
                    ),
                    displayedComponents: .date
                )
            } else {
                // No date picked yet: show none rather than today's date,
                // so the user doesn't save today by mistake.
                Button {
                    profile.weddingDate = Calendar.current.startOfDay(for: .now)
                } label: {
                    Label("Set Date", systemImage: "calendar.badge.plus")
                }
            }
        }
    }
}

#Preview {
    @Previewable @State var profile = UserProfile()
    Form {
        ProfileFormFields(profile: $profile)
    }
}
