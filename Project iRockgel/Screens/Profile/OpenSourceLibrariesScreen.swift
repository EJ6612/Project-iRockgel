//
//  OpenSourceLibrariesScreen.swift
//  Project iRockgel
//

import SwiftUI

/// A framework or library the app is built with.
private struct Library: Identifiable {
    let name: String
    let detail: String
    let url: URL

    var id: String { name }
}

/*
 * What the app is built with (SRS 6.3.5).
 *
 * MAINTENANCE: the iOS app uses no third-party libraries yet. When a
 * Swift package is added, list it here with its license.
 */
private let libraries = [
    Library(
        name: "SwiftUI",
        detail: "Apple",
        url: URL(string: "https://developer.apple.com/documentation/swiftui")!
    ),
    Library(
        name: "Foundation",
        detail: "Apple",
        url: URL(string: "https://developer.apple.com/documentation/foundation")!
    ),
    Library(
        name: "UIKit",
        detail: "Apple",
        url: URL(string: "https://developer.apple.com/documentation/uikit")!
    )
]

/// Lists the frameworks and libraries the app uses. Tapping one opens its
/// page in Safari.
struct OpenSourceLibrariesScreen: View {
    var body: some View {
        List {
            Section {
                ForEach(libraries) { library in
                    Link(destination: library.url) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(library.name)
                                    .foregroundStyle(.primary)
                                Text(library.detail)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.up.right.square")
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                }
            } footer: {
                Text("This app uses no third-party libraries. It is built only with Apple's frameworks, which are part of iOS.")
            }
        }
        .navigationTitle("Libraries")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack {
        OpenSourceLibrariesScreen()
    }
}
