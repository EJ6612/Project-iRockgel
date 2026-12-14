//
//  ContentView.swift
//  Project iRockgel
//
//  Created by Elijah Dodge on 12/7/26.
//

import SwiftUI
import SwiftData

/// The four sections in the bottom navigation strip (SRS R1.1).
enum AppTab: Hashable {
    case schedule
    case vendors
    case checklists
    case profile
}

/// The home screen: the bottom navigation strip and the screen for each
/// section. Selecting a tab opens its part of the app (SRS R1.1).
///
/// On iOS 26 and later the system draws the tab bar in Liquid Glass; on
/// iOS 18 it uses the standard iOS 18 tab bar (SRS R1.2).
struct ContentView: View {
    // Schedule opens first, as on Android.
    @State private var selectedTab: AppTab = .schedule

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Schedule", systemImage: "calendar", value: AppTab.schedule) {
                ScheduleScreen()
            }

            Tab("Vendors", systemImage: "storefront", value: AppTab.vendors) {
                VendorsScreen()
            }

            Tab("Checklists", systemImage: "checklist", value: AppTab.checklists) {
                ChecklistsScreen()
            }

            Tab("Profile", systemImage: "person", value: AppTab.profile) {
                ProfileScreen()
            }
        }
        // SRS R9.4: a tapped reminder opens its tab; the tab's screen then
        // opens the item.
        .onChange(of: ReminderRouter.shared.pending, initial: true) { _, target in
            switch target {
            case .event: selectedTab = .schedule
            case .checklist: selectedTab = .checklists
            case nil: break
            }
        }
        // An invite link opened from outside the app shows on the Wedding team screen.
        .onChange(of: TeamManager.shared.incomingLink, initial: true) { _, link in
            if link != nil { selectedTab = .profile }
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(PreviewData.container)
}
