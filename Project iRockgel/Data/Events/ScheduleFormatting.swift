//
//  ScheduleFormatting.swift
//  Project iRockgel
//

import Foundation

/// The Schedule tab's title and date header text.
enum ScheduleFormatting {
    /// The countdown shown as the tab's title (SRS 2.1): "120 days to go",
    /// "1 day to go", "Today's the day!", "3 days since the wedding", or
    /// "Schedule" when no wedding date is set.
    static func countdownTitle(weddingDay: Date?, today: Date = .now, calendar: Calendar = .current) -> String {
        guard let weddingDay else { return "Schedule" }
        let days = EventFormatting.dayDifference(from: today, to: weddingDay, calendar: calendar)
        switch days {
        case 0: return "Today's the day!"
        case 1: return "1 day to go"
        case 2...: return "\(days) days to go"
        case -1: return "1 day since the wedding"
        default: return "\(-days) days since the wedding"
        }
    }

    /// The line under the date in the header: "Wedding day", "Today",
    /// "Tomorrow", "Yesterday", "In 5 days" or "5 days ago".
    static func relativeDayText(
        day: Date,
        today: Date = .now,
        weddingDay: Date?,
        calendar: Calendar = .current
    ) -> String {
        if let weddingDay, calendar.isDate(day, inSameDayAs: weddingDay) {
            return "Wedding day"
        }
        let days = EventFormatting.dayDifference(from: today, to: day, calendar: calendar)
        switch days {
        case 0: return "Today"
        case 1: return "Tomorrow"
        case -1: return "Yesterday"
        case 2...: return "In \(days) days"
        default: return "\(-days) days ago"
        }
    }

    /// The time grid's markers (SRS R4.1): a time of day in minutes from
    /// midnight, in the phone's style, e.g. "00:00" and "23:59", or
    /// "12:00 AM" and "11:59 PM".
    static func timeText(minute: Int, calendar: Calendar = .current) -> String {
        let date = calendar.date(
            bySettingHour: minute / 60,
            minute: minute % 60,
            second: 0,
            of: calendar.startOfDay(for: .now)
        ) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    /// The marker for the start of `hour`, e.g. "09:00".
    static func hourText(_ hour: Int, calendar: Calendar = .current) -> String {
        timeText(minute: hour * 60, calendar: calendar)
    }
}

/// What to do with the old wedding day's events when the wedding date
/// changes (SRS 2.3.2.7).
enum WeddingDayChange {
    /// The events starting on `day`.
    static func events(startingOn day: Date, in events: [Event], calendar: Calendar = .current) -> [Event] {
        events.filter { !$0.isGone && calendar.isDate($0.start, inSameDayAs: day) }
    }

    /// Moves `events` from `oldDay` to `newDay`, keeping their times of day
    /// and lengths, and updates their reminders. A custom reminder moves
    /// with its event.
    static func move(_ events: [Event], from oldDay: Date, to newDay: Date, calendar: Calendar = .current) {
        let days = EventFormatting.dayDifference(from: oldDay, to: newDay, calendar: calendar)
        guard days != 0 else { return }
        for event in events {
            event.move(byDays: days)
            if let custom = event.customReminderAt {
                event.customReminderAt = calendar.date(byAdding: .day, value: days, to: custom)
            }
        }
    }
}
