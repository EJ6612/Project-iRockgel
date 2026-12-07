//
//  ProfileScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Profile section: the couple's details, app preferences and About (SRS 6).
struct ProfileScreen: View {
    var body: some View {
        NavigationStack {
            // Placeholder until this section is built.
            ContentUnavailableView(
                "Profile",
                systemImage: "person",
                description: Text("Coming soon.")
            )
            .navigationTitle("Profile")
        }
    }
}

#Preview {
    ProfileScreen()
}
