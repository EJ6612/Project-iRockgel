//
//  ScheduleScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Schedule section: the day view of the couple's events (SRS 2).
struct ScheduleScreen: View {
    var body: some View {
        NavigationStack {
            // Placeholder until this section is built.
            ContentUnavailableView(
                "Schedule",
                systemImage: "calendar",
                description: Text("Coming soon.")
            )
            .navigationTitle("Schedule")
        }
    }
}

#Preview {
    ScheduleScreen()
}
