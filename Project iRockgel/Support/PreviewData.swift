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
            container.mainContext.insert(Checklist(title: "Honeymoon packing"))
            return container
        } catch {
            fatalError("Could not create the preview data store: \(error)")
        }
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
