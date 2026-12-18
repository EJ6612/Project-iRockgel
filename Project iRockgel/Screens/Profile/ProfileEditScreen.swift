//
//  ProfileEditScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// The sheet for editing the couple's basic information (SRS R2.5): both
/// partners' names and the wedding date.
///
/// All three are required, as in onboarding (SRS R2.1). Nothing is saved
/// until the user taps Save, and cancelling with unsaved changes asks first.
///
/// When the wedding date changes and events start on the old date, the
/// user chooses whether to move them to the new date, delete them, or leave
/// them where they are (SRS R4.11).
struct ProfileEditScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var events: [Event]

    /// The profile as saved when the sheet opened, to spot unsaved changes.
    @State private var savedProfile: UserProfile
    /// The profile being edited.
    @State private var profile: UserProfile

    init() {
        let saved = UserProfile.loadSaved()
        _savedProfile = State(initialValue: saved)
        _profile = State(initialValue: saved)
    }

    /// The events on the old wedding day, waiting for the user to choose
    /// what happens to them.
    @State private var eventsOnOldDay: [Event] = []
    @State private var isAskingAboutOldDay = false

    private var hasUnsavedChanges: Bool {
        profile != savedProfile
    }

    private let nameOnly = TeamManager.shared.isNameOnly
    private let partnerNameLocked = TeamManager.shared.group.map { !$0.removed && $0.otherPartner != nil } ?? false

    var body: some View {
        NavigationStack {
            Form {
                ProfileFormFields(profile: $profile, nameOnly: nameOnly, partnerNameLocked: partnerNameLocked)

                if !profile.isComplete(nameOnly: nameOnly) {
                    Section {
                        Text(nameOnly ? "Your name is required." : "Both names and the wedding date are required.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .editorToolbar(
                hasUnsavedChanges: hasUnsavedChanges,
                canSave: profile.isComplete(nameOnly: nameOnly),
                discardMessage: "Your changes to your profile will not be saved."
            ) {
                save()
            }
            .confirmationDialog(
                eventsOnOldDay.count == 1
                    ? "1 event is on your old wedding day"
                    : "\(eventsOnOldDay.count) events are on your old wedding day",
                isPresented: $isAskingAboutOldDay,
                titleVisibility: .visible
            ) {
                Button("Move to New Date") {
                    finish { events, oldDay, newDay in
                        WeddingDayChange.move(events, from: oldDay, to: newDay)
                        try? modelContext.save()
                        events.forEach { EventReminders.update(for: $0) }
                    }
                }
                Button("Delete Them", role: .destructive) {
                    finish { events, _, _ in
                        events.forEach { EventStore.delete($0, in: modelContext) }
                    }
                }
                Button("Leave Them") {
                    finish { _, _, _ in }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Move them to the new date, delete them, or leave them where they are?")
            }
        }
    }

    /// Saves, first asking about the old wedding day's events if there are
    /// any and the date changed.
    private func save() {
        if let oldDay = savedProfile.weddingDate,
           let newDay = profile.weddingDate,
           !Calendar.current.isDate(oldDay, inSameDayAs: newDay) {
            let affected = WeddingDayChange.events(startingOn: oldDay, in: events)
            if !affected.isEmpty {
                eventsOnOldDay = affected
                isAskingAboutOldDay = true
                return
            }
        }
        profile.save()
        dismiss()
    }

    /// Does what the user chose with the old day's events, then saves.
    private func finish(_ action: (_ events: [Event], _ oldDay: Date, _ newDay: Date) -> Void) {
        if let oldDay = savedProfile.weddingDate, let newDay = profile.weddingDate {
            action(eventsOnOldDay, oldDay, newDay)
        }
        eventsOnOldDay = []
        profile.save()
        dismiss()
    }
}

#Preview {
    ProfileEditScreen()
        .modelContainer(PreviewData.container)
}
