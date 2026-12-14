//
//  EventReminders.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import UserNotifications

/// Schedules an event's reminder notification (SRS R9.2). Tapping it opens
/// the event (SRS R9.4, see `ReminderRouter`).
enum EventReminders {
    /// Replaces any reminder for `event` with one matching its current
    /// times and settings, or just removes it if no reminder is wanted.
    static func update(for event: Event) {
        cancel(for: event.id)

        guard !event.isGone,
              let firesAt = event.reminderDate,
              firesAt > .now  // A reminder in the past would never go off.
        else { return }

        let content = UNMutableNotificationContent()
        content.title = EventFormatting.reminderTitle(emoji: categoryEmoji(for: event), title: event.title)
        content.body = EventFormatting.reminderBody(start: event.start, location: event.location)
        content.sound = .default
        content.userInfo = [ReminderRouter.eventIDKey: event.id.uuidString]

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: firesAt
        )
        let request = UNNotificationRequest(
            identifier: identifier(for: event.id),
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    /// Updates the reminders of every event shown in the category with
    /// `categoryID` ("other" for events with none), e.g. after its emoji
    /// changes (SRS R9.6).
    static func updateAll(inCategory categoryID: String, in context: ModelContext) {
        let events = (try? context.fetch(FetchDescriptor<Event>())) ?? []
        for event in events where !event.isGone && event.categoryID == categoryID {
            update(for: event)
        }
    }

    /// The emoji of the event's category, or of "Other" if it has none.
    private static func categoryEmoji(for event: Event) -> String {
        var other: EventCategory?
        if event.categoryID == EventCategory.otherID, let context = event.modelContext {
            let otherID = EventCategory.otherID
            other = try? context.fetch(
                FetchDescriptor<EventCategory>(predicate: #Predicate { $0.id == otherID })
            ).first
        }
        return event.categoryStyle(other: other).emoji
    }

    static func cancel(for eventID: UUID) {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [identifier(for: eventID)])
    }

    private static func identifier(for eventID: UUID) -> String {
        "event-\(eventID.uuidString)"
    }
}
