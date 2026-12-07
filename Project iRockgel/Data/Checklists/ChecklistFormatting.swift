//
//  ChecklistFormatting.swift
//  Project iRockgel
//

import Foundation

/// How a checklist's date is shown in the list, on its page and in its
/// reminder.
enum ChecklistFormatting {
    /// The due date, with its time when set: "Sat, Apr 17, 2027 at 3:00 PM"
    /// or "Sat, Apr 17, 2027".
    static func dueText(day: Date, timeMinutes: Int?, dueDate: Date) -> String {
        let dayText = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
        guard timeMinutes != nil else { return dayText }
        return "\(dayText) at \(dueDate.formatted(date: .omitted, time: .shortened))"
    }

    static func dueText(for checklist: Checklist) -> String? {
        guard let day = checklist.dueDay, let dueDate = checklist.dueDate else { return nil }
        return dueText(day: day, timeMinutes: checklist.dueTimeMinutes, dueDate: dueDate)
    }

    /// The countdown to the due day (SRS 4.2.5): "Due today", "Due tomorrow",
    /// "12 days left", "Due yesterday" or "3 days ago".
    static func countdownText(dueDay: Date, today: Date = .now) -> String {
        let calendar = Calendar.current
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: today),
            to: calendar.startOfDay(for: dueDay)
        ).day ?? 0

        switch days {
        case 0: return "Due today"
        case 1: return "Due tomorrow"
        case 2...: return "\(days) days left"
        case -1: return "Due yesterday"
        default: return "\(-days) days ago"
        }
    }
}
