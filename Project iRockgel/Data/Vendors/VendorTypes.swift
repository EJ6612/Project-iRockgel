//
//  VendorTypes.swift
//  Project iRockgel
//

import Foundation

/// A suggested kind of vendor, shown as a one-tap choice in the editor.
struct VendorType: Identifiable {
    let emoji: String
    let label: String

    var id: String { label }
}

enum VendorTypes {
    /// The suggested vendor types, the same as on Android. Any other emoji
    /// can be chosen too.
    static let presets = [
        VendorType(emoji: "🏢", label: "General"),
        VendorType(emoji: "🏛️", label: "Venue"),
        VendorType(emoji: "📷", label: "Photographer"),
        VendorType(emoji: "🎥", label: "Videographer"),
        VendorType(emoji: "💐", label: "Florist"),
        VendorType(emoji: "🍽️", label: "Catering"),
        VendorType(emoji: "🎂", label: "Cake"),
        VendorType(emoji: "🎵", label: "Music"),
        VendorType(emoji: "🎧", label: "DJ"),
        VendorType(emoji: "👗", label: "Attire"),
        VendorType(emoji: "🤵", label: "Suits"),
        VendorType(emoji: "💇", label: "Hair"),
        VendorType(emoji: "💄", label: "Makeup"),
        VendorType(emoji: "💍", label: "Rings"),
        VendorType(emoji: "💒", label: "Officiant"),
        VendorType(emoji: "🎈", label: "Decor"),
        VendorType(emoji: "✉️", label: "Stationery"),
        VendorType(emoji: "🚗", label: "Transport"),
        VendorType(emoji: "🏨", label: "Lodging")
    ]

    /// The suggested type with this emoji, if there is one.
    static func preset(for emoji: String) -> VendorType? {
        presets.first { $0.emoji == emoji }
    }

    /// The last emoji in `text`, or nil if it has none. Lets the user type
    /// or paste an emoji while anything else is ignored, so a vendor's type
    /// is always a single emoji.
    static func lastEmoji(in text: String) -> String? {
        text.last(where: \.isEmoji).map(String.init)
    }
}

extension Character {
    /// True for an emoji, such as "📷", "✉️" or "👍🏽", and false for plain
    /// letters, digits and symbols, even those with an emoji form like "1".
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation
            || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}
