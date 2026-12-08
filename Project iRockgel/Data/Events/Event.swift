//
//  Event.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// A scheduled event on the calendar (SRS 2.2), with the properties from
/// SRS 2.2.4.
///
/// Deleting an event removes it from any vendor or checklist it was linked
/// to (SRS 1.4.1).
@Model
final class Event {
    var id: UUID = UUID()

    /// SRS 2.2.4.1.
    var title: String = ""

    /// SRS 2.2.4.2 and 2.2.4.3, saved with no time zone (see
    /// `LocalDateTimeText`). Use `start` and `end`.
    var startText: String = ""
    var endText: String = ""

    /// SRS 2.2.4.4. Nil shows as "Other".
    var category: EventCategory?

    /// SRS 2.2.4.5: minutes before the start to remind the user (0 = at the
    /// start), or nil for no reminder. Unused when `customReminderText` is set.
    var reminderMinutesBefore: Int?

    /// A reminder date and time the user picked instead, saved like
    /// `startText`. It stays put if the event moves.
    var customReminderText: String?

    /// SRS 2.2.4.6.
    var location: String = ""

    /// SRS 2.2.4.9.
    var notes: String = ""

    /// SRS 2.2.4.7. The same links as each vendor's `events`.
    @Relationship(deleteRule: .nullify, inverse: \Vendor.events)
    var vendors: [Vendor] = []

    /// SRS 2.2.4.8. The same links as each checklist's `events`.
    @Relationship(deleteRule: .nullify, inverse: \Checklist.events)
    var checklists: [Checklist] = []

    init(title: String, start: Date, end: Date) {
        self.title = title
        self.startText = LocalDateTimeText.text(from: start)
        self.endText = LocalDateTimeText.text(from: end)
    }

    var start: Date {
        get { LocalDateTimeText.date(from: startText) ?? .distantPast }
        set { startText = LocalDateTimeText.text(from: newValue) }
    }

    var end: Date {
        get { LocalDateTimeText.date(from: endText) ?? start }
        set { endText = LocalDateTimeText.text(from: newValue) }
    }

    var customReminderAt: Date? {
        get { customReminderText.flatMap(LocalDateTimeText.date(from:)) }
        set { customReminderText = newValue.map(LocalDateTimeText.text(from:)) }
    }

    /// When the reminder goes off, or nil if there is none.
    var reminderDate: Date? {
        if let customReminderAt {
            return customReminderAt
        }
        guard let reminderMinutesBefore else { return nil }
        return Calendar.current.date(byAdding: .minute, value: -reminderMinutesBefore, to: start)
    }

    /// The linked vendors by name, leaving out any being deleted.
    var sortedVendors: [Vendor] {
        vendors.filter { !$0.isGone }.sortedByName
    }

    /// The linked checklists by title, leaving out any being deleted.
    var sortedChecklists: [Checklist] {
        checklists.filter { !$0.isGone }.sortedByTitle
    }

    /// Moves the event earlier (negative) or later (positive), keeping its
    /// length (SRS 2.3.2.2).
    func move(byMinutes minutes: Int) {
        guard minutes != 0 else { return }
        let calendar = Calendar.current
        let newStart = calendar.date(byAdding: .minute, value: minutes, to: start) ?? start
        let newEnd = calendar.date(byAdding: .minute, value: minutes, to: end) ?? end
        start = newStart
        end = newEnd
    }

    /// Moves the event by whole days, keeping its times of day.
    func move(byDays days: Int) {
        guard days != 0 else { return }
        let calendar = Calendar.current
        let newStart = calendar.date(byAdding: .day, value: days, to: start) ?? start
        let newEnd = calendar.date(byAdding: .day, value: days, to: end) ?? end
        start = newStart
        end = newEnd
    }
}

extension Array where Element == Event {
    /// Earliest first, then by title.
    var sortedByStart: [Event] {
        sorted { first, second in
            if first.startText != second.startText {
                return first.start < second.start
            }
            return first.title.localizedStandardCompare(second.title) == .orderedAscending
        }
    }
}

/// Saving and deleting events, keeping their reminders up to date.
enum EventStore {
    /// Saves changes to an event and updates its reminder.
    static func saveChanges(to event: Event, in modelContext: ModelContext) {
        try? modelContext.save()
        EventReminders.update(for: event)
    }

    /// Deletes an event (SRS 2.2.2) and its reminder. Its links go with it.
    static func delete(_ event: Event, in modelContext: ModelContext) {
        EventReminders.cancel(for: event.id)
        modelContext.delete(event)
        try? modelContext.save()
    }
}
