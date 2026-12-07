//
//  AppModelContainer.swift
//  Project iRockgel
//

import SwiftData

/// Where the app keeps the couple's planning data on the phone (SRS 8.6).
/// Everything stays on the device (SRS 8.1, 8.2).
enum AppModelContainer {
    /// Every kind of saved record. Add new models here.
    static let schema = Schema([
        Checklist.self,
        ChecklistItem.self,
        Vendor.self,
        Event.self,
        EventCategory.self
    ])

    static let shared: ModelContainer = {
        do {
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            )
            // "Other" and the ready-made event categories (SRS 2.4).
            CategorySeeder.seedIfNeeded(in: container.mainContext)
            return container
        } catch {
            fatalError("Could not open the app's data store: \(error)")
        }
    }()
}
