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

/// An emoji picker: a grid of emoji to choose from with one tap. The
/// chosen one is ticked. Pair it with `EmojiField` for any other emoji.
struct EmojiPickerGrid: View {
    let suggestions: [String]
    @Binding var emoji: String

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 6) {
            ForEach(suggestions, id: \.self) { choice in
                let isSelected = choice == emoji
                Button {
                    emoji = choice
                } label: {
                    Text(choice)
                        .font(.title2)
                        .frame(width: 44, height: 44)
                        .background(
                            isSelected ? Color.accentColor.opacity(0.25) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 8)
                        )
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 8)
                                    .strokeBorder(.tint, lineWidth: 2)
                            }
                        }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(choice)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    @Previewable @State var emoji = "📌"
    Form {
        EmojiField(placeholder: "Type any emoji", emoji: $emoji)
    }
}
