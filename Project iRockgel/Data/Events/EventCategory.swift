//
//  EventCategory.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// A category for schedule events, e.g. "Ceremony 💍" in pink (SRS R5).
/// Event blocks are drawn in their category's colour with its emoji.
///
/// The built-in "Other" category can be renamed and recoloured but not
/// deleted. Events with no category, or whose category is deleted, show as
/// "Other" (SRS R5.4, test T-R5).
@Model
final class EventCategory {
    /// The `id` of the built-in "Other" category. The same as on Android.
    static let otherID = "other"

    /// A stable ID: "other", "starter_ceremony" and so on for the built-in
    /// ones, a random one for the user's own.
    var id: String = UUID().uuidString

    /// SRS R5.2a.
    var name: String = ""

    /// SRS R5.2b, as an ARGB number such as 0xFFF06292, as on Android.
    var colorARGB: Int = 0xFF9E9E9E

    /// SRS R5.2c.
    var emoji: String = "📌"

    /// The events in this category. Deleting the category leaves them with
    /// none, which shows as "Other".
    @Relationship(deleteRule: .nullify, inverse: \Event.category)
    var events: [Event] = []

    init(id: String = UUID().uuidString, name: String, colorARGB: Int, emoji: String) {
        self.id = id
        self.name = name
        self.colorARGB = colorARGB
        self.emoji = emoji
    }

    /// A new category that looks like `style`, with its `id`.
    convenience init(style: CategoryStyle) {
        self.init(id: style.id, name: style.name, colorARGB: style.colorARGB, emoji: style.emoji)
    }

    var isOther: Bool {
        id == Self.otherID
    }
}

/// What a category looks like on screen. A plain value, so an event with no
/// category can still be drawn as "Other".
struct CategoryStyle: Equatable {
    var id: String
    var name: String
    var emoji: String
    var colorARGB: Int

    init(_ category: EventCategory) {
        id = category.id
        name = category.name
        emoji = category.emoji
        colorARGB = category.colorARGB
    }

    init(id: String, name: String, emoji: String, colorARGB: Int) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.colorARGB = colorARGB
    }

    /// "Other" as first created, used if it can't be found.
    static let otherDefault = CategoryStyle(
        id: EventCategory.otherID,
        name: "Other",
        emoji: "📌",
        colorARGB: 0xFF9E9E9E
    )

    var color: Color {
        Color(argb: colorARGB)
    }

    /// Black or white, whichever is easier to read on the category's colour.
    var textColor: Color {
        Color.readableText(onARGB: colorARGB)
    }
}

extension Event {
    /// How to draw this event: its category, or "Other" if it has none.
    ///
    /// - Parameter other: the saved "Other" category, if it exists, so a
    ///   recoloured "Other" shows its new colour.
    func categoryStyle(other: EventCategory?) -> CategoryStyle {
        if let category, !category.isGone {
            return CategoryStyle(category)
        }
        if let other, !other.isGone {
            return CategoryStyle(other)
        }
        return .otherDefault
    }

    /// The category `id` the filter goes by: "other" if it has none.
    var categoryID: String {
        guard let category, !category.isGone else { return EventCategory.otherID }
        return category.id
    }
}

extension Array where Element == EventCategory {
    /// The saved "Other" category.
    var other: EventCategory? {
        first { $0.isOther }
    }

    /// By name, with "Other" last, as Android lists them.
    var sortedForDisplay: [EventCategory] {
        sorted { first, second in
            if first.isOther != second.isOther {
                return second.isOther
            }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }
}

/// Adds "Other" and the ready-made categories.
enum CategorySeeder {
    /// Remembers that the ready-made categories were added, so one the user
    /// deleted doesn't come back.
    private static let startersAddedKey = "starter_categories_added"

    /// Ready-made categories, the same as Android's. The user can edit or
    /// delete them like their own.
    static let starters = [
        CategoryStyle(id: "starter_photoshoot", name: "Photoshoot", emoji: "📷", colorARGB: 0xFF7986CB),
        CategoryStyle(id: "starter_ceremony", name: "Ceremony", emoji: "💍", colorARGB: 0xFFF06292),
        CategoryStyle(id: "starter_reception", name: "Reception", emoji: "🎈", colorARGB: 0xFFFFD54F),
        CategoryStyle(id: "starter_meal", name: "Meal", emoji: "🍽️", colorARGB: 0xFFFFB74D),
        CategoryStyle(id: "starter_dancing", name: "Dancing", emoji: "💃", colorARGB: 0xFFBA68C8),
        CategoryStyle(id: "starter_travel", name: "Travel", emoji: "🚗", colorARGB: 0xFF64B5F6),
        CategoryStyle(id: "starter_cleaning", name: "Cleaning", emoji: "🧹", colorARGB: 0xFF4DB6AC)
    ]

    /// Records that the ready-made categories were added, so they aren't
    /// added again, e.g. after restoring a backup that has its own (SRS R10.2).
    static func markStartersAdded(_ defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: startersAddedKey)
    }

    /// Makes sure "Other" exists, and adds the ready-made categories the
    /// first time. Safe to call at every launch.
    static func seedIfNeeded(in context: ModelContext, defaults: UserDefaults = .standard) {
        let existing = (try? context.fetch(FetchDescriptor<EventCategory>())) ?? []
        let existingIDs = Set(existing.map(\.id))

        if !existingIDs.contains(EventCategory.otherID) {
            context.insert(EventCategory(style: .otherDefault))
        }

        if !defaults.bool(forKey: startersAddedKey) {
            for starter in starters where !existingIDs.contains(starter.id) {
                context.insert(EventCategory(style: starter))
            }
            defaults.set(true, forKey: startersAddedKey)
        }

        try? context.save()
    }
}

/// Deleting categories.
enum CategoryStore {
    /// Deletes a category (SRS R5.4). Its events are left with none, so
    /// they show as "Other". "Other" itself can't be deleted.
    static func delete(_ category: EventCategory, in context: ModelContext) {
        guard !category.isOther else { return }
        context.delete(category)
        try? context.save()
        // Its events now show Other's emoji in their reminders (SRS R9.6).
        EventReminders.updateAll(inCategory: EventCategory.otherID, in: context)
    }

    /// What deleting the category does to its events.
    static func deleteMessage(for category: EventCategory) -> String {
        "Events in “\(category.name)” will move to Other. This can't be undone."
    }
}
