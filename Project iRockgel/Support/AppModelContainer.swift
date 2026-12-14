//
//  AppModelContainer.swift
//  Project iRockgel
//

import SwiftData

/// Where the app keeps the couple's planning data on the phone (SRS R14.1).
/// Everything stays on the device (SRS R14.1, R14.2).
enum AppModelContainer {
    /// Every kind of saved record. Add new models here.
    static let schema = Schema([
        Checklist.self,
        ChecklistItem.self,
        Vendor.self,
        Event.self,
        EventCategory.self,
        WeddingColour.self
    ])

    static let shared: ModelContainer = {
        do {
            let container = try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            )
            // "Other" and the ready-made event categories (SRS R5).
            CategorySeeder.seedIfNeeded(in: container.mainContext)
            return container
        } catch {
            fatalError("Could not open the app's data store: \(error)")
        }
    }()
}
