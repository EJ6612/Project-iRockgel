//
//  EmojiField.swift
//  Project iRockgel
//

import SwiftUI

/// A row for choosing any emoji: type or pick one from the emoji keyboard
/// and it becomes the chosen emoji, shown on the right. Anything that isn't
/// an emoji is ignored, and the field clears ready for another go.
struct EmojiField: View {
    let placeholder: String
    @Binding var emoji: String

    @State private var text = ""

    var body: some View {
        HStack {
            TextField(placeholder, text: $text)
            Text(emoji)
                .font(.title2)
                .accessibilityLabel("Chosen emoji: \(emoji)")
        }
        .onChange(of: text) { _, newText in
            guard !newText.isEmpty else { return }
            if let newEmoji = VendorTypes.lastEmoji(in: newText) {
                emoji = newEmoji
            }
            text = ""
        }
    }
}

#Preview {
    @Previewable @State var emoji = "📌"
    Form {
        EmojiField(placeholder: "Type any emoji", emoji: $emoji)
    }
}
