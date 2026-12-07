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
        !partnerOneName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !partnerTwoName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && weddingDate != nil
    }

    /// Both names joined with "&", leaving out any that are blank.
    var coupleNames: String {
        [partnerOneName, partnerTwoName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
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
        defaults.set(
            partnerOneName.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: StorageKeys.partnerOneName
        )
        defaults.set(
            partnerTwoName.trimmingCharacters(in: .whitespacesAndNewlines),
            forKey: StorageKeys.partnerTwoName
        )
        defaults.set(
            weddingDate.map(WeddingDateText.text(from:)) ?? "",
            forKey: StorageKeys.weddingDate
        )
    }
}

/// Converts the wedding date to and from the text it is saved as: an ISO
/// date such as "2027-04-17", the same format the Android app saves.
///
/// A date with no time or time zone means the wedding stays on the same day
/// if the phone changes time zone.
enum WeddingDateText {
    private static let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// The date at midnight local time, or nil for empty or unreadable text.
    static func date(from text: String) -> Date? {
        text.isEmpty ? nil : formatter.date(from: text)
    }

    static func text(from date: Date) -> String {
        formatter.string(from: date)
    }

    /// The date in the user's language, e.g. "Saturday, April 17, 2027".
    static func displayText(for date: Date) -> String {
        date.formatted(date: .complete, time: .omitted)
    }
}
