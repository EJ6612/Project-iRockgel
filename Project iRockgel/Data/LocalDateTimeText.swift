//
//  LocalDateTimeText.swift
//  Project iRockgel
//

import Foundation

/// Converts a date and time to and from the text it is saved as: a date and
/// time with no time zone, such as "2027-04-17T15:00", the same format the
/// Android app saves.
///
/// With no time zone, an event at 3:00 PM stays at 3:00 PM wherever the
/// phone is, which is what a wedding schedule should do.
nonisolated enum LocalDateTimeText {
    /// That date and time in the phone's time zone, or nil for unreadable
    /// text.
    static func date(from text: String) -> Date? {
        let parts = text.split(separator: "T", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let day = DayText.date(from: String(parts[0]))
        else { return nil }

        let timeParts = parts[1].split(separator: ":")
        guard timeParts.count >= 2,
              let hour = Int(timeParts[0]), (0..<24).contains(hour),
              let minute = Int(timeParts[1]), (0..<60).contains(minute)
        else { return nil }

        return Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day)
    }

    /// The text for `date`, to the minute.
    static func text(from date: Date) -> String {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return DayText.text(from: date) + String(format: "T%02d:%02d", time.hour ?? 0, time.minute ?? 0)
    }
}
