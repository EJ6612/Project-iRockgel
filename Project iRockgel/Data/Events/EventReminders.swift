//
//  EventReminders.swift
//  Project iRockgel
//

import Foundation
import UserNotifications

/// Schedules an event's reminder notification (SRS 2.2.4.5).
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
        content.title = event.title
        content.body = EventFormatting.reminderBody(
            start: event.start,
            firesAt: firesAt,
            location: event.location
        )
        content.sound = .default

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

    static func cancel(for eventID: UUID) {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [identifier(for: eventID)])
    }

    private static func identifier(for eventID: UUID) -> String {
        "event-\(eventID.uuidString)"
    }
}
