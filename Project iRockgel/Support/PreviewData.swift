//
//  PreviewData.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// Sample data for Xcode previews only, kept in memory.
enum PreviewData {
    static let container: ModelContainer = {
        do {
            let container = try ModelContainer(
                for: AppModelContainer.schema,
                configurations: ModelConfiguration(isStoredInMemoryOnly: true)
            )
            container.mainContext.insert(sampleChecklist)
            container.mainContext.insert(sampleVendor)
            sampleVendor.checklists = [sampleChecklist]
            container.mainContext.insert(Vendor(name: "Rose & Stem Florist"))
            container.mainContext.insert(Checklist(title: "Honeymoon packing"))

            // Categories and a day of events, today, so the Schedule
            // preview has something to show.
            let context = container.mainContext
            CategorySeeder.seedIfNeeded(in: context, defaults: UserDefaults(suiteName: "previews") ?? .standard)
            let categories = (try? context.fetch(FetchDescriptor<EventCategory>())) ?? []
            func category(_ id: String) -> EventCategory? {
                categories.first { $0.id == id }
            }

            context.insert(sampleEvent)
            sampleEvent.category = category("starter_ceremony")
            sampleEvent.vendors = [sampleVendor]
            sampleEvent.checklists = [sampleChecklist]

            for (title, startHour, endHour, categoryID) in [
                ("Hair & make-up", 9, 11, "starter_photoshoot"),
                ("Couple portraits", 10, 12, "starter_photoshoot"),
                ("Dinner", 17, 19, "starter_meal"),
                ("First dance", 19, 20, "starter_dancing")
            ] {
                let event = Event(title: title, start: time(startHour), end: time(endHour))
                context.insert(event)
                event.category = category(categoryID)
            }
            return container
        } catch {
            fatalError("Could not create the preview data store: \(error)")
        }
    }()

    /// Today at `hour` o'clock.
    private static func time(_ hour: Int) -> Date {
        Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: .now) ?? .now
    }

    static let sampleEvent: Event = {
        let event = Event(title: "Ceremony", start: time(14), end: time(15))
        event.reminderMinutesBefore = 60
        event.location = "St. Mary's Chapel"
        event.notes = "Rings with the best man."
        return event
    }()

    static let sampleVendor: Vendor = {
        let vendor = Vendor(name: "Golden Hour Photography")
        vendor.emoji = "📷"
        vendor.phone = "(555) 010-0199"
        vendor.isTextable = true
        vendor.email = "hello@example.com"
        vendor.address = "1 Infinite Loop, Cupertino, CA"
        vendor.notes = "Deposit paid. Final payment due a week before."
        return vendor
    }()

    static let sampleChecklist: Checklist = {
        let checklist = Checklist(title: "Book vendors")
        checklist.dueDayText = DayText.text(
            from: Calendar.current.date(byAdding: .day, value: 30, to: .now) ?? .now
        )
        checklist.dueTimeMinutes = 15 * 60
        checklist.items = [
            ChecklistItem(title: "Photographer", position: 0),
            ChecklistItem(title: "Florist", position: 1),
            ChecklistItem(title: "Caterer", position: 2)
        ]
        checklist.items[0].isComplete = true
        return checklist
    }()
}
