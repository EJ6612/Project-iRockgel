//
//  ChecklistsScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Checklists section: every checklist the couple has made (SRS 4).
struct ChecklistsScreen: View {
    var body: some View {
        NavigationStack {
            // Placeholder until this section is built.
            ContentUnavailableView(
                "Checklists",
                systemImage: "checklist",
                description: Text("Coming soon.")
            )
            .navigationTitle("Checklists")
        }
    }
}

#Preview {
    ChecklistsScreen()
}
