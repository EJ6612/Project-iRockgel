//
//  ChecklistsScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// The Checklists section: every checklist the couple has made (SRS R7.1,
/// test T-R7), sorted by title as on Android. Tapping one opens its page.
struct ChecklistsScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var checklists: [Checklist]

    @State private var path = NavigationPath()
    @State private var isAddingChecklist = false
    /// False for a viewer in a wedding team, who can't change the plan (SRS R11.1d).
    @Environment(\.canEditPlan) private var canEdit
    @State private var checklistToDelete: Checklist?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if checklists.isEmpty {
                    ContentUnavailableView {
                        Label("No Checklists", systemImage: "checklist")
                    } description: {
                        Text(canEdit ? "Tap + to create your first one." : "The couple hasn't made any yet.")
                    }
                } else {
                    List(checklists.sortedByTitle) { checklist in
                        NavigationLink(value: checklist) {
                            ChecklistRow(checklist: checklist)
                        }
                        // No destructive role: that would remove the row
                        // before the user confirms.
                        .swipeActions {
                            if canEdit {
                                Button("Delete", systemImage: "trash") {
                                    checklistToDelete = checklist
                                }
                                .tint(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Checklists")
            .toolbar {
                if canEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Checklist", systemImage: "plus") {
                            isAddingChecklist = true
                        }
                    }
                }
            }
            .planningDestinations()
            // SRS R7.2: a new checklist opens its page once saved, ready
            // for items.
            .onChange(of: ReminderRouter.shared.pending, initial: true) {
                openTappedReminder()
            }
            .sheet(isPresented: $isAddingChecklist) {
                ChecklistEditorScreen(checklist: nil, onSaved: { path.append($0) })
            }
            .confirmationDialog(
                "Delete this checklist?",
                isPresented: Binding(isPresent: $checklistToDelete),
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

extension ChecklistsScreen {
    /// SRS R9.4: opens the checklist whose reminder was tapped.
    fileprivate func openTappedReminder() {
        guard case let .checklist(id) = ReminderRouter.shared.pending else { return }
        ReminderRouter.shared.pending = nil
        guard let checklist = checklists.first(where: { !$0.isGone && $0.id == id }) else { return }

        isAddingChecklist = false
        path = NavigationPath()
        path.append(checklist)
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
                // SRS R7.3: the countdown to the checklist's date.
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
