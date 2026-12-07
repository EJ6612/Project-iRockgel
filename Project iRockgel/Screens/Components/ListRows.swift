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

#Preview {
    List {
        SubtitledText(title: "Title", subtitle: "Subtitle")
        ExternalLinkRow(
            title: "Source Code",
            subtitle: "View the project on GitHub",
            destination: AppInfo.repositoryURL
        )
    }
}
