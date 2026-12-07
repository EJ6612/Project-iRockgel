//
//  PlanningDestinations.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

extension View {
    /// Lets a tab's navigation stack open any checklist, vendor or event
    /// page, so linked items can be opened from wherever they are listed.
    ///
    /// Apply once, to the root view of each tab's `NavigationStack`.
    func planningDestinations() -> some View {
        navigationDestination(for: Checklist.self) { checklist in
            ChecklistDetailScreen(checklist: checklist)
        }
        .navigationDestination(for: Vendor.self) { vendor in
            VendorDetailScreen(vendor: vendor)
        }
        .navigationDestination(for: Event.self) { event in
            EventDetailScreen(event: event)
        }
    }
}
