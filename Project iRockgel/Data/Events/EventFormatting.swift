//
//  EventFormatting.swift
//  Project iRockgel
//

import Foundation

/// How an event's times and reminder are shown.
enum EventFormatting {
    /// "3:00 PM – 4:30 PM", or "11:00 PM – 1:00 AM (+1)" when it ends on a
    /// later day (SRS 2.3.2.5.1).
    static func timingText(start: Date, end: Date, calendar: Calendar = .current) -> String {
        let startText = start.formatted(date: .omitted, time: .shortened)
        let endText = end.formatted(date: .omitted, time: .shortened)
        let days = dayDifference(from: start, to: end, calendar: calendar)
        let base = "\(startText) – \(endText)"
        return days > 0 ? "\(base) (+\(days))" : base
    }

    /// The day and times, for the event's page: "Sat, Apr 17, 2027 ·
    /// 3:00 PM – 4:30 PM", or both days when it ends on a later day.
    static func fullTimingText(start: Date, end: Date, calendar: Calendar = .current) -> String {
        let startDay = dayText(start)
        let startTime = start.formatted(date: .omitted, time: .shortened)
        let endTime = end.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(start, inSameDayAs: end) {
            return "\(startDay) · \(startTime) – \(endTime)"
        }
        return "\(startDay) at \(startTime) – \(dayText(end)) at \(endTime)"
    }

    /// "Sat, Apr 17, 2027".
    static func dayText(_ date: Date) -> String {
        date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
    }

    /// Whole calendar days from `start`'s day to `end`'s day.
    static func dayDifference(from start: Date, to end: Date, calendar: Calendar = .current) -> Int {
        calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: start),
            to: calendar.startOfDay(for: end)
        ).day ?? 0
    }

    /// The reminder choices (SRS 2.2.4.5): minutes before the start, or nil
    /// for none. A custom date and time can be picked as well.
    static let reminderChoices: [Int?] = [nil, 0, 5, 15, 30, 60, 1440]

    /// "No reminder", "At start time", "15 minutes before", "1 hour
    /// before", "1 day before" and so on.
    static func reminderText(minutesBefore: Int?) -> String {
        guard let minutes = minutesBefore else { return "No reminder" }
        switch minutes {
        case 0:
            return "At start time"
        case let days where days % 1440 == 0:
            return days == 1440 ? "1 day before" : "\(days / 1440) days before"
        case let hours where hours % 60 == 0:
            return hours == 60 ? "1 hour before" : "\(hours / 60) hours before"
        default:
            return minutes == 1 ? "1 minute before" : "\(minutes) minutes before"
        }
    }

    /// The reminder as shown on the event's page.
    static func reminderText(for event: Event) -> String {
        if let custom = event.customReminderAt {
            return "\(dayText(custom)) at \(custom.formatted(date: .omitted, time: .shortened))"
        }
        return reminderText(minutesBefore: event.reminderMinutesBefore)
    }

    /// The reminder notification's text: "Starts at 3:00 PM · Chapel".
    ///
    /// - Parameter firesAt: when the reminder goes off.
    static func reminderBody(
        start: Date,
        firesAt: Date,
        location: String,
        calendar: Calendar = .current
    ) -> String {
        let startTime = start.formatted(date: .omitted, time: .shortened)
        let firesMinute = calendar.dateInterval(of: .minute, for: firesAt)?.start ?? firesAt
        let startMinute = calendar.dateInterval(of: .minute, for: start)?.start ?? start

        let text: String
        if firesMinute == startMinute {
            text = "Starting now"
        } else if firesMinute > startMinute {
            text = "Started at \(startTime)"
        } else if calendar.isDate(firesAt, inSameDayAs: start) {
            text = "Starts at \(startTime)"
        } else {
            let day = start.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            text = "\(day) at \(startTime)"
        }

        let place = location.trimmed
        return place.isEmpty ? text : "\(text) · \(place)"
    }
}
