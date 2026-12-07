//
//  LinkedEventsSections.swift
//  Project iRockgel
//

import Foundation
import SwiftUI

/// A detail page's "Linked Events" section: tap one to open its page.
/// Links are changed in the editor.
struct LinkedEventsSection: View {
    let events: [Event]

    var body: some View {
        Section("Linked Events") {
            if events.isEmpty {
                Text("No linked events.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events) { event in
                    NavigationLink(value: event) {
                        EventSummaryRow(event: event)
                    }
                }
            }
        }
    }
}

/// An editor's "Linked Events" section: tick the events to link.
struct LinkEventsSection: View {
    let events: [Event]
    let linkedIDs: Set<UUID>
    let onToggle: (Event) -> Void

    var body: some View {
        Section("Linked Events") {
            if events.isEmpty {
                Text("No events yet. Add them in the Schedule tab to link them here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(events.sortedByStart) { event in
                    LinkToggleRow(isLinked: linkedIDs.contains(event.id)) {
                        onToggle(event)
                    } content: {
                        EventSummaryRow(event: event)
                    }
                }
            }
        }
    }
}

/// An event's title, with its day and times below.
struct EventSummaryRow: View {
    let event: Event

    var body: some View {
        Label {
            SubtitledText(
                title: event.title,
                subtitle: "\(EventFormatting.dayText(event.start)) · "
                    + EventFormatting.timingText(start: event.start, end: event.end)
            )
        } icon: {
            Text(event.category.flatMap { $0.isGone ? nil : $0.emoji } ?? CategoryStyle.otherDefault.emoji)
        }
    }
}
