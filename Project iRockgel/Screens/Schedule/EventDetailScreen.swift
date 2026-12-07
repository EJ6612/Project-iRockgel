//
//  EventDetailScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// One event's page (SRS 2.2.4): every detail, with the linked vendors and
/// checklists, each of which opens its page. Editing happens in the editor,
/// opened with Edit.
struct EventDetailScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Query private var categories: [EventCategory]

    let event: Event

    @State private var isEditing = false
    /// Set by the editor when the event is deleted, so this page closes
    /// once the editor has.
    @State private var wasDeleted = false

    var body: some View {
        // The sheet sits outside the if/else, so the editor stays open while
        // it deletes the event and this page swaps content.
        Group {
            if event.isGone {
                ContentUnavailableView(
                    "Event Deleted",
                    systemImage: "trash",
                    description: Text("This event no longer exists.")
                )
            } else {
                details
            }
        }
        .navigationTitle(event.isGone ? "" : event.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !event.isGone {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") {
                        isEditing = true
                    }
                }
            }
        }
        .sheet(isPresented: $isEditing, onDismiss: {
            if wasDeleted {
                dismiss()
            }
        }) {
            EventEditorScreen(event: event, onDeleted: { wasDeleted = true })
        }
    }

    private var details: some View {
        let style = event.categoryStyle(other: categories.other)

        return List {
            Section {
                VStack(spacing: 8) {
                    Text(style.emoji)
                        .font(.system(size: 40))
                        .frame(width: 72, height: 72)
                        .background(style.color, in: Circle())
                        .accessibilityHidden(true)

                    Text(event.title)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    Text(style.name)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            Section("When") {
                Label(
                    EventFormatting.fullTimingText(start: event.start, end: event.end),
                    systemImage: "clock"
                )
                Label(EventFormatting.reminderText(for: event), systemImage: "bell")
            }

            // SRS 2.2.4.6: opens in Maps.
            if !event.location.isEmpty {
                Section("Location") {
                    if let url = ContactLinks.mapsURL(address: event.location) {
                        Link(destination: url) {
                            Label(event.location, systemImage: "mappin.and.ellipse")
                        }
                    } else {
                        Label(event.location, systemImage: "mappin.and.ellipse")
                    }
                }
            }

            if !event.notes.isEmpty {
                Section("Notes") {
                    Text(event.notes)
                        .textSelection(.enabled)
                }
            }

            // SRS 2.2.4.7. Tap one to open its page.
            Section("Linked Vendors") {
                if event.sortedVendors.isEmpty {
                    Text("No linked vendors.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(event.sortedVendors) { vendor in
                        NavigationLink(value: vendor) {
                            Label {
                                Text(vendor.name)
                            } icon: {
                                Text(vendor.emoji)
                            }
                        }
                    }
                }
            }

            // SRS 2.2.4.8.
            Section("Linked Checklists") {
                if event.sortedChecklists.isEmpty {
                    Text("No linked checklists.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(event.sortedChecklists) { checklist in
                        NavigationLink(value: checklist) {
                            SubtitledText(
                                title: checklist.title,
                                subtitle: ChecklistFormatting.dueText(for: checklist)
                            )
                        }
                    }
                }
            }
        }
    }
}

#Preview {
    NavigationStack {
        EventDetailScreen(event: PreviewData.sampleEvent)
            .planningDestinations()
    }
    .modelContainer(PreviewData.container)
}
