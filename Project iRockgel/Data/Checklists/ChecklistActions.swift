//
//  ChecklistActions.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// Changes to a checklist's items (SRS 4.3). Each one is saved straight
/// away, like ticking a box on paper.
extension Checklist {
    /// Adds an item at the bottom (SRS 4.3.1). Blank text is ignored.
    func addItem(titled title: String) {
        let cleanedTitle = title.trimmed
        guard !cleanedTitle.isEmpty else { return }

        let nextPosition = (items.map(\.position).max() ?? -1) + 1
        items.append(ChecklistItem(title: cleanedTitle, position: nextPosition))
        saveChanges()
    }

    /// Marks an item complete, or incomplete if it already is (SRS 4.3.3.1-2).
    func toggle(_ item: ChecklistItem) {
        item.isComplete.toggle()
        saveChanges()
    }

    /// Changes an item's text. Blank text is ignored.
    func rename(_ item: ChecklistItem, to newTitle: String) {
        let cleanedTitle = newTitle.trimmed
        guard !cleanedTitle.isEmpty, cleanedTitle != item.title else { return }

        item.title = cleanedTitle
        saveChanges()
    }

    /// Removes items (SRS 4.3.2).
    func delete(_ itemsToDelete: [ChecklistItem]) {
        let ids = Set(itemsToDelete.map(\.persistentModelID))
        // Taken out of the list first, so screens stop showing them at once.
        items.removeAll { ids.contains($0.persistentModelID) }
        for item in itemsToDelete {
            modelContext?.delete(item)
        }
        saveChanges()
    }

    /// Moves items in the order `sortedItems` shows them (SRS 4.3.3.3), with
    /// the same arguments as a list's `onMove`.
    func moveItems(fromOffsets source: IndexSet, toOffset destination: Int) {
        // Array.move(fromOffsets:toOffset:) belongs to SwiftUI, so the same
        // thing is done here by hand: take the moved items out, then put them
        // back in front of the item that was at `destination`.
        let current = sortedItems
        let moving = source.map { current[$0] }
        var reordered = current.enumerated()
            .filter { !source.contains($0.offset) }
            .map(\.element)
        let insertionIndex = destination - source.count(where: { $0 < destination })
        reordered.insert(contentsOf: moving, at: insertionIndex)
        renumber(reordered)
    }

    /// Moves one item up (-1) or down (+1) a place.
    func move(_ item: ChecklistItem, by offset: Int) {
        var reordered = sortedItems
        guard let index = reordered.firstIndex(of: item),
              reordered.indices.contains(index + offset)
        else { return }

        reordered.swapAt(index, index + offset)
        renumber(reordered)
    }

    /// Numbers the items 0, 1, 2... in the given order, so the order stays
    /// right even if earlier positions had gaps or repeats.
    private func renumber(_ orderedItems: [ChecklistItem]) {
        for (index, item) in orderedItems.enumerated() where item.position != index {
            item.position = index
        }
        saveChanges()
    }

    /// Saves, and schedules the reminder again so its "[n] items left"
    /// stays right (SRS R9.3).
    private func saveChanges() {
        try? modelContext?.save()
        ChecklistReminders.update(for: self)
    }
}

/// Deleting whole checklists.
enum ChecklistStore {
    /// Deletes a checklist, its items and its reminder (SRS 4.2.2).
    static func delete(_ checklist: Checklist, in modelContext: ModelContext) {
        ChecklistReminders.cancel(for: checklist.id)
        modelContext.delete(checklist)
        try? modelContext.save()
    }
}
