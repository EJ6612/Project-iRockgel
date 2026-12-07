//
//  ChecklistReminders.swift
//  Project iRockgel
//

import Foundation
import UserNotifications

/// Schedules a checklist's reminder notification for when it is due.
///
/// As on Android, a checklist with a date but no time is reminded at the
/// start of that day.
enum ChecklistReminders {
    /// Replaces any reminder for `checklist` with one matching its current
    /// date and settings, or just removes it if no reminder is wanted.
    static func update(for checklist: Checklist) {
        cancel(for: checklist.id)

        guard checklist.remind,
              let dueDate = checklist.dueDate,
              dueDate > .now  // A reminder in the past would never go off.
        else { return }

        let content = UNMutableNotificationContent()
        content.title = checklist.title
        content.body = bodyText(dueDate: dueDate, hasTime: checklist.dueTimeMinutes != nil)
        content.sound = .default

        let components = Calendar.current.dateComponents(
            [.year, .month, .day, .hour, .minute],
            from: dueDate
        )
        let request = UNNotificationRequest(
            identifier: identifier(for: checklist.id),
            content: content,
            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
        )
        UNUserNotificationCenter.current().add(request)
    }

    static func cancel(for checklistID: UUID) {
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: [identifier(for: checklistID)])
    }

    /// "Due today at 3:00 PM", or "Due today". The reminder goes off on the
    /// due day, so it is always "today".
    private static func bodyText(dueDate: Date, hasTime: Bool) -> String {
        hasTime ? "Due today at \(dueDate.formatted(date: .omitted, time: .shortened))" : "Due today"
    }

    private static func identifier(for checklistID: UUID) -> String {
        "checklist-\(checklistID.uuidString)"
    }
}
