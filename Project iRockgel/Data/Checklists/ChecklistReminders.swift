//
//  ChecklistReminders.swift
//  Project iRockgel
//

import Foundation
import UserNotifications

/// Schedules a checklist's reminder notification for when it is due
/// (SRS R9.3): its title, and how many items are left. With no time it
/// goes off at 00:00 that day. Tapping it opens the checklist (SRS R9.4).
///
/// The count is fixed when the reminder is scheduled, so it is scheduled
/// again whenever the checklist's items change (see `ChecklistActions`).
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
        content.body = bodyText(itemsLeft: checklist.items.count - checklist.completedCount)
        content.sound = .default
        content.userInfo = [ReminderRouter.checklistIDKey: checklist.id.uuidString]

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

    /// "[n] items left" (SRS R9.3), e.g. "2 items left" or "1 item left".
    static func bodyText(itemsLeft: Int) -> String {
        itemsLeft == 1 ? "1 item left" : "\(itemsLeft) items left"
    }

    private static func identifier(for checklistID: UUID) -> String {
        "checklist-\(checklistID.uuidString)"
    }
}
