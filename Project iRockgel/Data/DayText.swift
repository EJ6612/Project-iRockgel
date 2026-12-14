//
//  DayText.swift
//  Project iRockgel
//

import Foundation

/// Converts a calendar day, such as the wedding date or a checklist's date,
/// to and from the text it is saved as: an ISO date such as "2027-04-17",
/// the same format the Android app saves.
///
/// Saving a plain day, with no time or time zone, keeps it on the same day
/// if the phone changes time zone.
nonisolated enum DayText {
    /// Always the Gregorian calendar, whatever calendar the phone uses, so
    /// the saved text means the same day everywhere.
    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }

    /// The start of that day in local time, or nil for empty, unreadable or
    /// impossible dates such as "2027-02-30".
    ///
    /// Built from date components rather than with a DateFormatter, which
    /// returns nil for days whose midnight is skipped by a daylight saving
    /// change in some time zones.
    static func date(from text: String) -> Date? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2])
        else { return nil }

        let components = DateComponents(year: year, month: month, day: day)
        guard components.isValidDate(in: calendar),
              let date = calendar.date(from: components)
        else { return nil }
        return calendar.startOfDay(for: date)
    }

    static func text(from date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0, components.month ?? 0, components.day ?? 0
        )
    }

    /// The day in the user's language, e.g. "Saturday, April 17, 2027".
    static func displayText(for date: Date) -> String {
        date.formatted(date: .complete, time: .omitted)
    }
}
