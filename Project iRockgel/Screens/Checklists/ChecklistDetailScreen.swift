//
//  ChecklistDetailScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// One checklist's page: its date, countdown, progress and items.
///
/// Items are managed right here, and each change is saved straight away
/// (SRS R7.4): tap to tick or untick, add at the bottom, swipe to delete,
/// drag or use an item's menu to reorder, and rename from the menu. The
/// title and date are changed in the editor.
///
/// The linked vendors and events are listed at the bottom; tap one to open
/// its page.
struct ChecklistDetailScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.canEdit) private var canEdit

    let checklist: Checklist

    @State private var isEditing = false
    /// Set by the editor when the checklist is deleted, so this page closes
    /// once the editor has.
    @State private var wasDeleted = false

    @State private var newItemTitle = ""
    @FocusState private var isNewItemFieldFocused: Bool

    @State private var itemBeingRenamed: ChecklistItem?
    @State private var renameText = ""

    /// On while the items show drag handles to reorder them (SRS R7.4e).
    @State private var editMode: EditMode = .inactive

    var body: some View {
        // The sheet and alert sit outside the if/else, so the editor stays
        // open while it deletes the checklist and this page swaps content.
        Group {
            if checklist.isGone {
                ContentUnavailableView(
                    "Checklist Deleted",
                    systemImage: "trash",
                    description: Text("This checklist no longer exists.")
                )
            } else {
                itemsList
            }
        }
        .navigationTitle(checklist.isGone ? "" : checklist.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !checklist.isGone && canEdit {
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
            ChecklistEditorScreen(checklist: checklist, onDeleted: { wasDeleted = true })
        }
        .alert("Rename Item", isPresented: Binding(isPresent: $itemBeingRenamed)) {
            TextField("Item", text: $renameText)
            Button("Save") {
                if let item = itemBeingRenamed {
                    checklist.rename(item, to: renameText)
                }
            }
            .disabled(renameText.trimmed.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
    }

    private var itemsList: some View {
        let items = checklist.sortedItems

        return List {
            // The date, countdown and progress.
            if checklist.dueDay != nil || !items.isEmpty {
                Section {
                    if let dueText = ChecklistFormatting.dueText(for: checklist),
                       let dueDay = checklist.dueDay {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dueText)
                                // SRS R7.3.
                                Text(ChecklistFormatting.countdownText(dueDay: dueDay))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "calendar")
                        }
                    }

                    // SRS R7.2d: with no time, it shows as 00:00.
                    if let reminderText = ChecklistFormatting.reminderText(for: checklist) {
                        Label("Reminder: \(reminderText)", systemImage: "bell")
                    }

                    if !items.isEmpty {
                        ChecklistProgress(checklist: checklist)
                    }
                }
            }

            Section {
                // On a view-only phone, items can't be ticked, changed,
                // moved or deleted (SRS R11.1d).
                ForEach(items) { item in
                    ChecklistItemRow(item: item) {
                        checklist.toggle(item)
                    }
                    .disabled(!canEdit)
                    .contextMenu {
                        if canEdit {
                            itemMenu(for: item, in: items)
                        }
                    }
                }
                .onMove(perform: canEdit ? { source, destination in
                    checklist.moveItems(fromOffsets: source, toOffset: destination)
                } : nil)
                .onDelete(perform: canEdit ? { offsets in
                    checklist.delete(offsets.map { items[$0] })
                } : nil)

                // SRS R7.4a: add an item at the bottom. The field stays
                // focused after adding, ready for the next one; Done on an
                // empty field closes the keyboard.
                if canEdit {
                    TextField("New item", text: $newItemTitle)
                        .focused($isNewItemFieldFocused)
                        .submitLabel(.done)
                        .onSubmit {
                            guard !newItemTitle.trimmed.isEmpty else {
                                newItemTitle = ""
                                isNewItemFieldFocused = false
                                return
                            }
                            checklist.addItem(titled: newItemTitle)
                            newItemTitle = ""
                            isNewItemFieldFocused = true
                        }
                }
            } header: {
                HStack {
                    Text("Items")
                    Spacer()
                    // SRS R7.4e: shows drag handles to reorder by dragging.
                    // Long-pressing an item also lets it be dragged.
                    if canEdit && (items.count > 1 || editMode.isEditing) {
                        Button(editMode.isEditing ? "Done" : "Reorder") {
                            withAnimation {
                                editMode = editMode.isEditing ? .inactive : .active
                            }
                        }
                        .font(.subheadline)
                        .textCase(nil)
                    }
                }
            }

            // SRS R7.2e. Tap one to open its page; links are changed in
            // the editor.
            Section("Linked Vendors") {
                if checklist.sortedVendors.isEmpty {
                    Text("No linked vendors.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(checklist.sortedVendors) { vendor in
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

            // SRS R7.2e.
            LinkedEventsSection(events: checklist.sortedEvents)
        }
        .environment(\.editMode, $editMode)
    }

    /// An item's long-press menu: rename (SRS R7.4b), move (SRS R7.4e) and
    /// delete (SRS R7.4c).
    @ViewBuilder
    private func itemMenu(for item: ChecklistItem, in items: [ChecklistItem]) -> some View {
        Button("Rename", systemImage: "pencil") {
            renameText = item.title
            itemBeingRenamed = item
        }

        Button("Move Up", systemImage: "arrow.up") {
            checklist.move(item, by: -1)
        }
        .disabled(item == items.first)

        Button("Move Down", systemImage: "arrow.down") {
            checklist.move(item, by: 1)
        }
        .disabled(item == items.last)

        Button("Delete", systemImage: "trash", role: .destructive) {
            checklist.delete([item])
        }
    }
}

/// One item: a tick circle and its text. Completed items are ticked and
/// crossed out. Tapping anywhere on the row ticks or unticks it.
private struct ChecklistItemRow: View {
    let item: ChecklistItem
    let onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 12) {
                Image(systemName: item.isComplete ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.isComplete ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))

                // SRS R7.4a: the item as plain text.
                Text(item.title)
                    .strikethrough(item.isComplete)
                    .foregroundStyle(item.isComplete ? .secondary : .primary)
            }
        }
        // Read by VoiceOver as one item with its state (SRS R15.3).
        .accessibilityLabel(item.title)
        .accessibilityValue(item.isComplete ? "Complete" : "Incomplete")
        .accessibilityHint("Double-tap to mark as \(item.isComplete ? "incomplete" : "complete")")
    }
}

#Preview {
    NavigationStack {
        ChecklistDetailScreen(checklist: PreviewData.sampleChecklist)
            .planningDestinations()
    }
    .modelContainer(PreviewData.container)
}
