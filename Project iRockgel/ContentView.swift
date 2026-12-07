//
//  ContentView.swift
//  Project iRockgel
//
//  Created by Elijah Dodge on 12/7/26.
//

import SwiftUI
import SwiftData

/// The four sections in the bottom navigation strip (SRS 1.1.3).
enum AppTab: Hashable {
    case schedule
    case vendors
    case checklists
    case profile
}

/// The home screen: the bottom navigation strip and the screen for each
/// section. Selecting a tab opens its part of the app (SRS 1.1.3.1).
///
/// On iOS 26 and later the system draws the tab bar in Liquid Glass; on
/// iOS 18 it uses the standard iOS 18 tab bar (SRS 1.1.2).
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
    }
}

#Preview {
    ContentView()
        .modelContainer(PreviewData.container)
}
