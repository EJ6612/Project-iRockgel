//
//  ChecklistEditorScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI
import UIKit
import UserNotifications

/// The sheet for adding a new checklist or editing one (SRS 4.2.1, 4.2.3,
/// 4.2.4): its title, its optional date, time and reminder, and its linked
/// vendors. Items are added on the checklist's own page.
///
/// Like Edit Profile, nothing is saved until Save is tapped, and cancelling
/// with unsaved changes asks first.
///
/// TODO: linked events (SRS 4.2.4.4), once the Schedule tab is built.
struct ChecklistEditorScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Query private var vendors: [Vendor]

    /// The checklist being edited, or nil for a new one.
    private let checklist: Checklist?
    private let onSaved: (Checklist) -> Void
    private let onDeleted: () -> Void

    /// The draft as it was when the sheet opened, to spot unsaved changes.
    @State private var originalDraft: ChecklistDraft
    @State private var draft: ChecklistDraft

    @State private var isShowingDiscardDialog = false
    @State private var isShowingDeleteDialog = false
    @State private var notificationsAreOff = false
    @FocusState private var isTitleFocused: Bool

    /// - Parameters:
    ///   - checklist: the checklist to edit, or nil to add a new one.
    ///   - onSaved: called with the checklist after saving.
    ///   - onDeleted: called after the checklist is deleted.
    init(
        checklist: Checklist?,
        onSaved: @escaping (Checklist) -> Void = { _ in },
        onDeleted: @escaping () -> Void = {}
    ) {
        self.checklist = checklist
        self.onSaved = onSaved
        self.onDeleted = onDeleted

        // A deleted checklist can't be read. This sheet can be rebuilt just
        // after it deletes the checklist, so that case gets an empty draft.
        let draft = checklist.flatMap { $0.isGone ? nil : ChecklistDraft(checklist: $0) }
            ?? ChecklistDraft()
        _originalDraft = State(initialValue: draft)
        _draft = State(initialValue: draft)
    }

    private var isNewChecklist: Bool {
        checklist == nil
    }

    private var hasUnsavedChanges: Bool {
        draft != originalDraft
    }

    var body: some View {
        NavigationStack {
            Form {
                // SRS 4.2.4.1: required.
                Section("Title") {
                    TextField("Title", text: $draft.title)
                        .focused($isTitleFocused)
                        .textInputAutocapitalization(.sentences)
                }

                dateSection

                // SRS 4.2.4.5: tick the vendors to link.
                Section("Linked Vendors") {
                    if vendors.isEmpty {
                        Text("No vendors yet. Add them in the Vendors tab to link them here.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(vendors.sortedByName) { vendor in
                            LinkToggleRow(
                                title: "\(vendor.emoji) \(vendor.name)",
                                isLinked: draft.linkedVendorIDs.contains(vendor.id)
                            ) {
                                draft.toggleLink(to: vendor)
                            }
                        }
                    }
                }

                // SRS 4.2.2: delete (editing only).
                if !isNewChecklist {
                    Section {
                        Button("Delete Checklist", role: .destructive) {
                            isShowingDeleteDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(isNewChecklist ? "New Checklist" : "Edit Checklist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
                        .confirmationDialog(
                            "Discard changes?",
                            isPresented: $isShowingDiscardDialog,
                            titleVisibility: .visible
                        ) {
                            Button("Discard Changes", role: .destructive) {
                                dismiss()
                            }
                            Button("Keep Editing", role: .cancel) {}
                        } message: {
                            Text("Your changes to this checklist will not be saved.")
                        }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.isValid)
                }
            }
            .confirmationDialog(
                "Delete this checklist?",
                isPresented: $isShowingDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Delete Checklist", role: .destructive, action: delete)
            } message: {
                Text("Its items will be deleted too. This can't be undone.")
            }
            .onAppear {
                if isNewChecklist {
                    isTitleFocused = true
                }
            }
            .task(id: draft.remind) {
                await checkNotificationAccess()
            }
        }
        // Swiping the sheet down would lose unsaved changes, so it is
        // blocked while there are any. Cancel asks first instead.
        .interactiveDismissDisabled(hasUnsavedChanges)
    }

    /// SRS 4.2.4.3: an optional date, with an optional time and a reminder.
    @ViewBuilder
    private var dateSection: some View {
        Section {
            if let dueDay = draft.dueDay {
                DatePicker(
                    "Date",
                    selection: Binding(
                        get: { dueDay },
                        set: { draft.dueDay = Calendar.current.startOfDay(for: $0) }
                    ),
                    displayedComponents: .date
                )

                Toggle("Time", isOn: $draft.hasTime.animation())
                if draft.hasTime {
                    DatePicker("Time", selection: $draft.time, displayedComponents: .hourAndMinute)
                }

                Toggle("Remind Me", isOn: $draft.remind)

                Button("Remove Date", role: .destructive) {
                    withAnimation {
                        draft.removeDate()
                    }
                }
            } else {
                Button {
                    withAnimation {
                        draft.addDate()
                    }
                } label: {
                    Label("Add Date", systemImage: "calendar.badge.plus")
                }
            }
        } header: {
            Text("Date")
        } footer: {
            reminderFooter
        }
    }

    /// Explains when the reminder goes off, or why it won't.
    @ViewBuilder
    private var reminderFooter: some View {
        if let reminderDate = draft.reminderDate {
            if reminderDate <= .now {
                Text("This reminder time has already passed, so it won't go off.")
            } else if notificationsAreOff {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Notifications are turned off for this app, so the reminder won't show.")
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            openURL(url)
                        }
                    }
                    .font(.footnote)
                }
            } else if !draft.hasTime {
                Text("With no time set, the reminder goes off at the start of the day.")
            }
        }
    }

    /// When the reminder is switched on, asks for notification access if
    /// the system hasn't asked yet, and notes whether it was refused.
    private func checkNotificationAccess() async {
        guard draft.remind else { return }

        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
        notificationsAreOff = await center.notificationSettings().authorizationStatus == .denied
    }

    private func cancel() {
        if hasUnsavedChanges {
            isShowingDiscardDialog = true
        } else {
            dismiss()
        }
    }

    private func save() {
        let target: Checklist
        if let checklist {
            target = checklist
        } else {
            target = Checklist(title: "")
            modelContext.insert(target)
        }

        draft.apply(to: target, vendors: vendors)
        try? modelContext.save()
        ChecklistReminders.update(for: target)

        onSaved(target)
        dismiss()
    }

    private func delete() {
        guard let checklist else { return }
        // Told first, so the checklist's page knows to close too.
        onDeleted()
        ChecklistStore.delete(checklist, in: modelContext)
        dismiss()
    }
}

#Preview("New") {
    ChecklistEditorScreen(checklist: nil)
        .modelContainer(PreviewData.container)
}

#Preview("Edit") {
    ChecklistEditorScreen(checklist: PreviewData.sampleChecklist)
        .modelContainer(PreviewData.container)
}
