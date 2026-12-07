//
//  UserProfile.swift
//  Project iRockgel
//

import Foundation

/// The names under which the app's settings are saved in `UserDefaults`.
///
/// Renaming a key loses what was saved under the old name. The names match
/// the Android app's DataStore keys so backups can be shared later (SRS 7.4).
enum StorageKeys {
    static let partnerOneName = "partner_one_name"
    static let partnerTwoName = "partner_two_name"
    static let weddingDate = "wedding_date"
    static let themeMode = "theme_mode"
}

/// The couple's basic information (SRS 5.2 and 6.1): both partners' names
/// and the wedding date.
///
/// Onboarding and the Edit Profile screen fill one of these in and save it
/// only when the user taps Save.
struct UserProfile: Equatable {
    var partnerOneName = ""
    var partnerTwoName = ""
    /// The wedding day at midnight, or nil if it hasn't been set yet.
    var weddingDate: Date?

    /// True when every required detail is filled in (SRS 5.2).
    var isComplete: Bool {
        !partnerOneName.trimmed.isEmpty && !partnerTwoName.trimmed.isEmpty && weddingDate != nil
    }

    /// Both names joined with "&", leaving out any that are blank.
    var coupleNames: String {
        [partnerOneName.trimmed, partnerTwoName.trimmed]
            .filter { !$0.isEmpty }
            .joined(separator: " & ")
    }

    /// The profile as last saved.
    static func loadSaved(from defaults: UserDefaults = .standard) -> UserProfile {
        UserProfile(
            partnerOneName: defaults.string(forKey: StorageKeys.partnerOneName) ?? "",
            partnerTwoName: defaults.string(forKey: StorageKeys.partnerTwoName) ?? "",
            weddingDate: WeddingDateText.date(
                from: defaults.string(forKey: StorageKeys.weddingDate) ?? ""
            )
        )
    }

    /// Saves the profile. Screens that read these keys with `@AppStorage`
    /// update straight away.
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(partnerOneName.trimmed, forKey: StorageKeys.partnerOneName)
        defaults.set(partnerTwoName.trimmed, forKey: StorageKeys.partnerTwoName)
        defaults.set(
            weddingDate.map(WeddingDateText.text(from:)) ?? "",
            forKey: StorageKeys.weddingDate
        )
    }
}

private extension String {
    /// The text without spaces or line breaks at either end.
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Converts the wedding date to and from the text it is saved as: an ISO
/// date such as "2027-04-17", the same format the Android app saves.
///
/// Saving a plain day, with no time or time zone, keeps the wedding on the
/// same day if the phone changes time zone.
enum WeddingDateText {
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

    /// The date in the user's language, e.g. "Saturday, April 17, 2027".
    static func displayText(for date: Date) -> String {
        date.formatted(date: .complete, time: .omitted)
    }
}
