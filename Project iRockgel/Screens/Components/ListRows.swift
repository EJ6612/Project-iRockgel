//
//  ListRows.swift
//  Project iRockgel
//

import SwiftUI

/// A list row's text: a title with an optional smaller grey line below it.
struct SubtitledText: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .foregroundStyle(.primary)
            if let subtitle {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// A list row that opens a web page in Safari, marked with an arrow icon.
struct ExternalLinkRow: View {
    let title: String
    var subtitle: String?
    let destination: URL

    var body: some View {
        Link(destination: destination) {
            HStack {
                SubtitledText(title: title, subtitle: subtitle)

                Spacer()

                // Decorative: VoiceOver already announces a link.
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A row for linking or unlinking something in an editor, with a tick
/// when it is linked. The whole row is tappable.
struct LinkToggleRow<Content: View>: View {
    let isLinked: Bool
    let onToggle: () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        Button(action: onToggle) {
            HStack {
                content
                    .foregroundStyle(.primary)
                Spacer()
                if isLinked {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.tint)
                        .fontWeight(.semibold)
                }
            }
            .contentShape(Rectangle())
        }
        // VoiceOver reads it as a selectable item, selected when linked.
        .accessibilityAddTraits(isLinked ? .isSelected : [])
    }
}

extension LinkToggleRow where Content == Text {
    /// A row showing just `title`.
    init(title: String, isLinked: Bool, onToggle: @escaping () -> Void) {
        self.init(isLinked: isLinked, onToggle: onToggle) {
            Text(title)
        }
    }
}

#Preview {
    List {
        SubtitledText(title: "Title", subtitle: "Subtitle")
        ExternalLinkRow(
            title: "Source Code",
            subtitle: "View the project on GitHub",
            destination: AppInfo.repositoryURL
        )
        LinkToggleRow(title: "Linked", isLinked: true) {}
        LinkToggleRow(title: "Not linked", isLinked: false) {}
    }
}
