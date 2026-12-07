//
//  ChecklistsScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// The Checklists section: every checklist the couple has made (SRS 4.1,
/// testing f.d), sorted by title as on Android. Tapping one opens its page.
struct ChecklistsScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var checklists: [Checklist]

    @State private var path: [Checklist] = []
    @State private var isAddingChecklist = false
    @State private var checklistToDelete: Checklist?

    /// Sorted here rather than by the query, so capital and small letters
    /// sort together ("apples" before "Bread").
    private var sortedChecklists: [Checklist] {
        checklists.sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if checklists.isEmpty {
                    ContentUnavailableView {
                        Label("No Checklists", systemImage: "checklist")
                    } description: {
                        Text("Tap + to create your first one.")
                    }
                } else {
                    List(sortedChecklists) { checklist in
                        NavigationLink(value: checklist) {
                            ChecklistRow(checklist: checklist)
                        }
                        // No destructive role: that would remove the row
                        // before the user confirms.
                        .swipeActions {
                            Button("Delete", systemImage: "trash") {
                                checklistToDelete = checklist
                            }
                            .tint(.red)
                        }
                    }
                }
            }
            .navigationTitle("Checklists")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Checklist", systemImage: "plus") {
                        isAddingChecklist = true
                    }
                }
            }
            .navigationDestination(for: Checklist.self) { checklist in
                ChecklistDetailScreen(checklist: checklist)
            }
            // SRS 4.2.1: a new checklist opens its page once saved, ready
            // for items.
            .sheet(isPresented: $isAddingChecklist) {
                ChecklistEditorScreen(checklist: nil, onSaved: { path.append($0) })
            }
            .confirmationDialog(
                "Delete this checklist?",
                isPresented: Binding(
                    get: { checklistToDelete != nil },
                    set: { if !$0 { checklistToDelete = nil } }
                ),
                titleVisibility: .visible,
                presenting: checklistToDelete
            ) { checklist in
                Button("Delete Checklist", role: .destructive) {
                    ChecklistStore.delete(checklist, in: modelContext)
                }
            } message: { checklist in
                Text("“\(checklist.title)” and its items will be deleted. This can't be undone.")
            }
        }
    }
}

/// One checklist in the list: its title, date, countdown and progress.
private struct ChecklistRow: View {
    let checklist: Checklist

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(checklist.title)
                .font(.headline)
                .lineLimit(2)

            if let dueText = ChecklistFormatting.dueText(for: checklist),
               let dueDay = checklist.dueDay {
                // SRS 4.2.5: the countdown to the checklist's date.
                Text("\(dueText) · \(ChecklistFormatting.countdownText(dueDay: dueDay))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            ChecklistProgress(checklist: checklist)
        }
        .padding(.vertical, 4)
    }
}

/// "3 of 5 done" with a progress bar, or "No items yet".
struct ChecklistProgress: View {
    let checklist: Checklist

    var body: some View {
        let total = checklist.items.count
        let done = checklist.completedCount

        if total == 0 {
            Text("No items yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("\(done) of \(total) done")
                    .font(.subheadline)
                ProgressView(value: Double(done), total: Double(total))
                    // The text above already says the same.
                    .accessibilityHidden(true)
            }
        }
    }
}

#Preview {
    ChecklistsScreen()
        .modelContainer(PreviewData.container)
}
