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
    /// The new wedding date would end syncing with the team at once (SRS R11.4f).
    @State private var isAskingAboutSyncEnd = false
    @State private var syncEndConfirmed = false

    private var hasUnsavedChanges: Bool {
        profile != savedProfile
    }

    var body: some View {
        NavigationStack {
            Form {
                ProfileFormFields(profile: $profile)

                if !profile.isComplete {
                    Section {
                        Text("Both names and the wedding date are required.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Edit Profile")
            .navigationBarTitleDisplayMode(.inline)
            .editorToolbar(
                hasUnsavedChanges: hasUnsavedChanges,
                canSave: profile.isComplete,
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
                        for event in events { EventReminders.update(for: event) }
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
            .alert("Stop Syncing with Your Team?", isPresented: $isAskingAboutSyncEnd) {
                Button("Save and Stop Syncing", role: .destructive) {
                    syncEndConfirmed = true
                    save()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Syncing with your wedding team stops \(syncDays) days after the wedding. With this date, it stops for everyone in the team at once, and can't be turned back on. Check the date if that isn't what you meant.")
            }
        }
    }

    /// Saves, first asking about the old wedding day's events if there are
    /// any and the date changed.
    private func save() {
        if !syncEndConfirmed, endsTeamSync {
            isAskingAboutSyncEnd = true
            return
        }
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

    /// True if the new date would end a server-first team's sync that the
    /// saved date keeps going: a date mistyped in the past would otherwise
    /// end it for the whole team at the next sync.
    private var endsTeamSync: Bool {
        guard let state = TeamManager.shared.state, !state.removed, state.group.server != nil,
              let newDay = profile.weddingDate
        else { return false }
        let extended = state.syncExtended ?? false
        let saved = savedProfile.weddingDate.map(DayText.text(from:))
        return SyncEnd.hasEnded(wedding: DayText.text(from: newDay), extended: extended, now: .now)
            && !SyncEnd.hasEnded(wedding: saved, extended: extended, now: .now)
    }

    private var syncDays: Int {
        TeamManager.shared.state?.syncExtended == true ? SyncEnd.extendedDays : SyncEnd.days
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
