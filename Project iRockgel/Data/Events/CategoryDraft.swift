//
//  CategoryDraft.swift
//  Project iRockgel
//

import Foundation

/// A category's name, colour and emoji while they are being edited
/// (SRS 2.4.1). Nothing is saved until `apply(to:)`.
struct CategoryDraft: Equatable {
    var name = ""
    var colorARGB = CategoryColors.choices[0].argb
    var emoji = "📌"

    init() {}

    init(category: EventCategory) {
        name = category.name
        colorARGB = category.colorARGB
        emoji = category.emoji
    }

    /// A category needs a name and an emoji (SRS 2.4.1).
    var isValid: Bool {
        !name.trimmed.isEmpty && !emoji.isEmpty
    }

    func apply(to category: EventCategory) {
        category.name = name.trimmed
        category.colorARGB = colorARGB
        category.emoji = emoji
    }
}

/// The colours a category can have: the same 14 as the Android app.
enum CategoryColors {
    struct Choice: Identifiable {
        let name: String
        let argb: Int
        var id: Int { argb }
    }

    static let choices = [
        Choice(name: "Red", argb: 0xFFE57373),
        Choice(name: "Pink", argb: 0xFFF06292),
        Choice(name: "Purple", argb: 0xFFBA68C8),
        Choice(name: "Deep Purple", argb: 0xFF9575CD),
        Choice(name: "Indigo", argb: 0xFF7986CB),
        Choice(name: "Blue", argb: 0xFF64B5F6),
        Choice(name: "Teal", argb: 0xFF4DB6AC),
        Choice(name: "Green", argb: 0xFF81C784),
        Choice(name: "Lime", argb: 0xFFDCE775),
        Choice(name: "Amber", argb: 0xFFFFD54F),
        Choice(name: "Orange", argb: 0xFFFFB74D),
        Choice(name: "Brown", argb: 0xFFA1887F),
        Choice(name: "Grey", argb: 0xFF9E9E9E),
        Choice(name: "Blue Grey", argb: 0xFF90A4AE)
    ]
}

/// One-tap emoji for categories (SRS R5.2c): the starters' and other
/// wedding events', the same as the Android app's, and a microphone. Any
/// other emoji can be picked from the keyboard.
enum CategoryEmojis {
    static let suggestions = [
        "💍", "📷", "🎈", "🍽️", "💃", "🚗", "🧹", "💐", "🎂", "🥂",
        "🎵", "🎤", "💄", "👗", "🤵", "💒", "⛪", "🏨", "✈️", "📝", "⭐", "📌"
    ]
}
