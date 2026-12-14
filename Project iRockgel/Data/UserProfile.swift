//
//  UserProfile.swift
//  Project iRockgel
//

import Foundation

/// The names under which the app's settings are saved in `UserDefaults`.
///
/// Renaming a key loses what was saved under the old name. The names match
/// the Android app's DataStore keys so backups can be shared later (SRS R10).
enum StorageKeys {
    static let partnerOneName = "partner_one_name"
    static let partnerTwoName = "partner_two_name"
    static let weddingDate = "wedding_date"
    static let themeMode = "theme_mode"
}

/// The couple's basic information (SRS R2.1 and R2.5): both partners' names
/// and the wedding date.
///
/// Onboarding and the Edit Profile screen fill one of these in and save it
/// only when the user taps Save.
struct UserProfile: Equatable {
    var partnerOneName = ""
    var partnerTwoName = ""
    /// The wedding day at midnight, or nil if it hasn't been set yet.
    var weddingDate: Date?

    /// True when every required detail is filled in (SRS R2.1).
    var isComplete: Bool {
        !partnerOneName.trimmed.isEmpty && !partnerTwoName.trimmed.isEmpty && weddingDate != nil
    }

    /// True once the required information is filled in. `nameOnly` for a
    /// coordinator or viewer in a wedding team, who only gives their own
    /// name: the couple's names and the date are the team's (SRS R11.2c).
    func isComplete(nameOnly: Bool) -> Bool {
        nameOnly ? !partnerOneName.trimmed.isEmpty : isComplete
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
            weddingDate: DayText.date(
                from: defaults.string(forKey: StorageKeys.weddingDate) ?? ""
            )
        )
    }

    /// Saves the profile. Screens that read these keys with `@AppStorage`
    /// update straight away.
    func save(to defaults: UserDefaults = .standard) {
        defaults.set(partnerOneName.trimmed, forKey: StorageKeys.partnerOneName)
        defaults.set(partnerTwoName.trimmed, forKey: StorageKeys.partnerTwoName)
        let dateText = weddingDate.map(DayText.text(from:)) ?? ""
        if dateText != (defaults.string(forKey: StorageKeys.weddingDate) ?? "") {
            // Later than the last change, even if the clock went back, so a
            // wedding team keeps this edit as the newest (SRS R11.4e).
            let previous = (defaults.object(forKey: StorageKeys.weddingDateUpdatedAt) as? NSNumber)?.int64Value ?? 0
            let now = Int64(Date.now.timeIntervalSince1970 * 1000)
            defaults.set(max(now, previous + 1), forKey: StorageKeys.weddingDateUpdatedAt)
        }
        defaults.set(dateText, forKey: StorageKeys.weddingDate)
    }
}
