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
        Vendor.self
    ])

    static let shared: ModelContainer = {
        do {
            return try ModelContainer(
                for: schema,
                configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: false)
            )
        } catch {
            fatalError("Could not open the app's data store: \(error)")
        }
    }()
}
