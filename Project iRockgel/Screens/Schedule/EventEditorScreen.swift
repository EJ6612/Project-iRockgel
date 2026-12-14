//
//  EventEditorScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI
import UIKit

/// The sheet for adding a new event or editing one (SRS 2.2.1, 2.2.3,
/// 2.2.4): title, start and end, category, reminder, location, linked
/// vendors and checklists, and notes.
///
/// Like the other editors, nothing is saved until Save is tapped, and
/// cancelling with unsaved changes asks first.
struct EventEditorScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openURL) private var openURL
    @Query private var categories: [EventCategory]
    @Query private var vendors: [Vendor]
    @Query private var checklists: [Checklist]

    /// The event being edited, or nil for a new one.
    private let event: Event?
    private let onDeleted: () -> Void

    @State private var originalDraft: EventDraft
    @State private var draft: EventDraft

    @State private var isShowingDeleteDialog = false
    @State private var isShowingTimeProblem = false
    /// Why the saved reminder won't show, if it won't (SRS R9.7).
    @State private var reminderWarning: ReminderWarning?
    /// A new event once saved, so saving again can't add a second one.
    @State private var savedEvent: Event?
    @State private var isManagingCategories = false
    @State private var notificationsAreOff = false
    @FocusState private var isTitleFocused: Bool

    /// - Parameters:
    ///   - event: the event to edit, or nil to add a new one.
    ///   - day: the day a new event goes on.
    ///   - startMinute: when a new event starts, in minutes after midnight,
    ///     or nil for 9:00 AM.
    ///   - onDeleted: called after the event is deleted.
    init(event: Event?, day: Date = .now, startMinute: Int? = nil, onDeleted: @escaping () -> Void = {}) {
        self.event = event
        self.onDeleted = onDeleted

        // A deleted event can't be read. This sheet can be rebuilt just
        // after it deletes the event, so that case gets a new draft.
        let draft = event.flatMap { $0.isGone ? nil : EventDraft(event: $0) } ?? EventDraft(day: day, startMinute: startMinute)
        _originalDraft = State(initialValue: draft)
        _draft = State(initialValue: draft)
    }

    private var isNewEvent: Bool {
        event == nil
    }

    private var hasUnsavedChanges: Bool {
        draft != originalDraft
    }

    var body: some View {
        NavigationStack {
            Form {
                // SRS 2.2.4.1: required.
                Section("Title") {
                    TextField("Title", text: $draft.title)
                        .focused($isTitleFocused)
                        .textInputAutocapitalization(.sentences)
                }

                timeSection
                categorySection
                reminderSection

                // SRS 2.2.4.6.
                Section("Location") {
                    TextField("Location", text: $draft.location, axis: .vertical)
                        .textContentType(.fullStreetAddress)
                        .lineLimit(1...3)
                }

                // SRS 2.2.4.7.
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

                // SRS 2.2.4.8.
                Section("Linked Checklists") {
                    if checklists.isEmpty {
                        Text("No checklists yet. Add them in the Checklists tab to link them here.")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(checklists.sortedByTitle) { checklist in
                            LinkToggleRow(
                                title: checklist.title,
                                isLinked: draft.linkedChecklistIDs.contains(checklist.id)
                            ) {
                                draft.toggleLink(to: checklist)
                            }
                        }
                    }
                }

                // SRS 2.2.4.9.
                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...)
                }

                // SRS 2.2.2: delete (editing only).
                if !isNewEvent {
                    Section {
                        Button("Delete Event", role: .destructive) {
                            isShowingDeleteDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(isNewEvent ? "New Event" : "Edit Event")
            .navigationBarTitleDisplayMode(.inline)
            .editorToolbar(
                hasUnsavedChanges: hasUnsavedChanges,
                // A bad end time doesn't disable Save: tapping it says
                // what is wrong instead (SRS R3, test T-R3 step 5).
                canSave: draft.hasTitle,
                discardMessage: "Your changes to this event will not be saved.",
                onSave: save
            )
            .reminderWarningAlert($reminderWarning) {
                dismiss()
            }
            .alert("Can't Save Event", isPresented: $isShowingTimeProblem) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(draft.timeProblem ?? "")
            }
            .confirmationDialog(
                "Delete this event?",
                isPresented: $isShowingDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Delete Event", role: .destructive, action: delete)
            } message: {
                Text("This can't be undone.")
            }
            .sheet(isPresented: $isManagingCategories, onDismiss: {
                // The chosen category may have been deleted, leaving the
                // event in "Other". That isn't an unsaved change.
                let ids = Set(categories.map(\.id))
                if !ids.contains(draft.categoryID) {
                    draft.categoryID = EventCategory.otherID
                }
                if !ids.contains(originalDraft.categoryID) {
                    originalDraft.categoryID = EventCategory.otherID
                }
            }) {
                CategoriesScreen()
            }
            .onAppear {
                if isNewEvent {
                    isTitleFocused = true
                }
            }
            .task(id: draft.reminderDate) {
                await checkNotificationAccess()
            }
        }
    }

    /// SRS R3.2b. The end can be on a later day (SRS R4.8), but must be
    /// after the start. It isn't held back in the picker, so a wrong end
    /// can be seen and is explained.
    private var timeSection: some View {
        Section {
            DatePicker("Starts", selection: $draft.start)
            DatePicker("Ends", selection: $draft.end)
        } header: {
            Text("Time")
        } footer: {
            if let problem = draft.timeProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            }
        }
    }

    /// SRS R3.2c and R3.3: any category, changed at any time. A new event
    /// starts in "Other" (SRS R5.4).
    private var categorySection: some View {
        Section("Category") {
            Picker("Category", selection: $draft.categoryID) {
                ForEach(categories.sortedForDisplay) { category in
                    Text("\(category.emoji) \(category.name)")
                        .tag(category.id)
                }
            }
            .pickerStyle(.navigationLink)

            Button("Manage Categories", systemImage: "tag") {
                isManagingCategories = true
            }
        }
    }

    /// SRS 2.2.4.5: a preset time before the start, or a custom time.
    private var reminderSection: some View {
        Section {
            Picker("Remind Me", selection: reminderChoice) {
                ForEach(EventFormatting.reminderChoices, id: \.self) { minutes in
                    Text(EventFormatting.reminderText(minutesBefore: minutes))
                        .tag(ReminderChoice.minutes(minutes))
                }
                Text("Custom…")
                    .tag(ReminderChoice.custom)
            }

            if let custom = draft.customReminderAt {
                DatePicker(
                    "Remind At",
                    selection: Binding(get: { custom }, set: { draft.customReminderAt = $0 })
                )
            }
        } header: {
            Text("Reminder")
        } footer: {
            reminderFooter
        }
    }

    private enum ReminderChoice: Hashable {
        case minutes(Int?)
        case custom
    }

    private var reminderChoice: Binding<ReminderChoice> {
        Binding(
            get: {
                draft.hasCustomReminder ? .custom : .minutes(draft.reminderMinutesBefore)
            },
            set: { choice in
                switch choice {
                case let .minutes(minutes):
                    draft.chooseReminder(minutesBefore: minutes)
                case .custom where !draft.hasCustomReminder:
                    draft.chooseCustomReminder()
                case .custom:
                    break
                }
            }
        )
    }

    /// Explains why the reminder won't go off, if it won't.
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
            }
        }
    }

    /// When a reminder is chosen, asks for notification access if the
    /// system hasn't asked yet, and notes whether it was refused.
    private func checkNotificationAccess() async {
        guard draft.reminderDate != nil else { return }

        await NotificationAccess.requestIfUndecided()
        notificationsAreOff = await NotificationAccess.isDenied()
    }

    private func save() {
        // SRS R3.2b: refused, with a message, and nothing is changed.
        guard draft.endIsValid else {
            isShowingTimeProblem = true
            return
        }

        let target: Event
        if let existing = event ?? savedEvent {
            target = existing
        } else {
            target = Event(title: "", start: draft.start, end: draft.end)
            modelContext.insert(target)
            savedEvent = target
        }

        draft.apply(to: target, categories: categories, vendors: vendors, checklists: checklists)
        EventStore.saveChanges(to: target, in: modelContext)

        // SRS R9.7: says so if the reminder won't show, then closes.
        let reminderDate = target.reminderDate
        Task {
            if let warning = await ReminderWarning.check(reminderAt: reminderDate) {
                reminderWarning = warning
            } else {
                dismiss()
            }
        }
    }

    private func delete() {
        guard let event else { return }
        // Told first, so the event's page knows to close too.
        onDeleted()
        EventStore.delete(event, in: modelContext)
        dismiss()
    }
}

#Preview("New") {
    EventEditorScreen(event: nil)
        .modelContainer(PreviewData.container)
}

#Preview("Edit") {
    EventEditorScreen(event: PreviewData.sampleEvent)
        .modelContainer(PreviewData.container)
}
