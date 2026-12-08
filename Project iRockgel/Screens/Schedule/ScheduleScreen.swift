//
//  ScheduleScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI
import UIKit

/// The Schedule section: one day at a time of the couple's events and
/// timed checklist reminders (SRS 2.1, 2.3).
///
/// The title counts down to the wedding. Arrows, a swipe or the date picker
/// change the day; the toolbar jumps to today or the wedding day, filters
/// by category and manages categories. Long-press an event and drag it to
/// move it (SRS 2.3.2.2).
struct ScheduleScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Query private var events: [Event]
    @Query private var checklists: [Checklist]
    @Query private var categories: [EventCategory]
    @AppStorage(StorageKeys.weddingDate) private var weddingDateText = ""

    @State private var path = NavigationPath()
    /// The day shown, at midnight.
    @State private var day = Calendar.current.startOfDay(for: .now)
    @State private var today = Calendar.current.startOfDay(for: .now)
    /// Which way the last day change went, for the slide animation.
    @State private var isMovingForward = true

    /// SRS 2.3.1: categories hidden by the filter, by `id`.
    @State private var hiddenCategoryIDs: Set<String> = []
    @State private var showsChecklistReminders = true
    /// True while an event is held to move it, when swipes don't change day.
    @State private var isMovingEvent = false

    @State private var isAddingEvent = false
    @State private var isPickingDate = false
    @State private var isManagingCategories = false
    @State private var isEditingProfile = false

    private var weddingDay: Date? {
        DayText.date(from: weddingDateText)
    }

    /// True if anything is hidden. A hidden category that has since been
    /// deleted doesn't count: its events now show as "Other".
    private var isFiltering: Bool {
        !showsChecklistReminders || categories.contains { hiddenCategoryIDs.contains($0.id) }
    }

    /// The day's layout, with the filter applied.
    private var schedule: DaySchedule {
        let shownEvents = events.filter { !$0.isGone && !hiddenCategoryIDs.contains($0.categoryID) }
        let shownChecklists = showsChecklistReminders
            ? checklists.filter { !$0.isGone && $0.remind }
            : []
        return DaySchedule(day: day, events: shownEvents, checklists: shownChecklists)
    }

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                DateHeader(
                    day: day,
                    today: today,
                    weddingDay: weddingDay,
                    onPrevious: { go(toOffset: -1) },
                    onNext: { go(toOffset: 1) },
                    onPick: { isPickingDate = true }
                )

                Divider()

                DayView(
                    schedule: schedule,
                    otherCategory: categories.other,
                    onOpenEvent: { path.append($0) },
                    onOpenChecklist: { path.append($0) },
                    onMoveEvent: { move($0, byMinutes: $1) },
                    onMovingChanged: { isMoving in
                        if isMoving {
                            isMovingEvent = true
                        } else {
                            // After the swipe below has seen the drag end.
                            Task { isMovingEvent = false }
                        }
                    }
                )
                .id(day)
                .transition(.push(from: isMovingForward ? .trailing : .leading))
                // A horizontal swipe changes the day.
                .simultaneousGesture(
                    DragGesture(minimumDistance: 30)
                        .onEnded { value in
                            guard !isMovingEvent else { return }
                            let width = value.translation.width
                            guard abs(width) > 80, abs(width) > abs(value.translation.height) * 2 else { return }
                            go(toOffset: width < 0 ? 1 : -1)
                        }
                )
                .clipped()
            }
            .overlay(alignment: .bottomTrailing) {
                addButton
            }
            .navigationTitle(ScheduleFormatting.countdownTitle(weddingDay: weddingDay, today: today))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbar }
            .planningDestinations()
            .sheet(isPresented: $isAddingEvent) {
                EventEditorScreen(event: nil, day: day)
            }
            .sheet(isPresented: $isPickingDate) {
                DatePickerSheet(day: day) { picked in
                    go(to: picked)
                }
            }
            .sheet(isPresented: $isManagingCategories) {
                CategoriesScreen()
            }
            .sheet(isPresented: $isEditingProfile) {
                ProfileEditScreen()
            }
            .task {
                // A new day starts at midnight, or a time zone change.
                for await _ in NotificationCenter.default.notifications(
                    named: UIApplication.significantTimeChangeNotification
                ) {
                    refreshToday()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshToday()
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button("Today", systemImage: "calendar.badge.clock") {
                go(to: today)
            }
            .disabled(day == today)

            // Opens Edit Profile if no wedding date is set yet.
            Button("Wedding Day", systemImage: "heart") {
                if let weddingDay {
                    go(to: weddingDay)
                } else {
                    isEditingProfile = true
                }
            }
        }

        ToolbarItemGroup(placement: .topBarTrailing) {
            filterMenu

            Button("Categories", systemImage: "tag") {
                isManagingCategories = true
            }
        }
    }

    /// SRS 2.3.1: show or hide each category and the checklist reminders.
    private var filterMenu: some View {
        Menu {
            Section("Categories") {
                ForEach(categories.sortedForDisplay) { category in
                    Toggle(
                        "\(category.emoji) \(category.name)",
                        isOn: Binding(
                            get: { !hiddenCategoryIDs.contains(category.id) },
                            set: { isShown in
                                if isShown {
                                    hiddenCategoryIDs.remove(category.id)
                                } else {
                                    hiddenCategoryIDs.insert(category.id)
                                }
                            }
                        )
                    )
                }
            }

            Toggle("Checklist Reminders", isOn: $showsChecklistReminders)

            if isFiltering {
                Button("Show Everything", systemImage: "eye") {
                    hiddenCategoryIDs = []
                    showsChecklistReminders = true
                }
            }
        } label: {
            Label(
                "Filter",
                systemImage: isFiltering
                    ? "line.3.horizontal.decrease.circle.fill"
                    : "line.3.horizontal.decrease.circle"
            )
        }
        .menuActionDismissBehavior(.disabled)
    }

    /// SRS 2.2.1: add an event on the day shown.
    private var addButton: some View {
        Button {
            isAddingEvent = true
        } label: {
            Image(systemName: "plus")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 56, height: 56)
                .background(.tint, in: Circle())
                .shadow(radius: 4, y: 2)
        }
        .padding(20)
        .accessibilityLabel("Add Event")
    }

    private func go(toOffset days: Int) {
        let target = Calendar.current.date(byAdding: .day, value: days, to: day) ?? day
        go(to: target)
    }

    private func go(to target: Date) {
        let target = Calendar.current.startOfDay(for: target)
        guard target != day else { return }

        let isForward = target > day
        guard isForward != isMovingForward else {
            withAnimation(.easeInOut(duration: 0.25)) {
                day = target
            }
            return
        }
        // The outgoing day slides out the way it was drawn to, so the new
        // direction must be drawn before the day changes.
        isMovingForward = isForward
        Task {
            withAnimation(.easeInOut(duration: 0.25)) {
                day = target
            }
        }
    }

    /// Picks up a new day, e.g. after midnight. If today was shown, the new
    /// today is shown instead.
    private func refreshToday() {
        let newToday = Calendar.current.startOfDay(for: .now)
        guard newToday != today else { return }
        if day == today {
            day = newToday
        }
        today = newToday
    }

    /// SRS 2.3.2.2: moves an event, keeping its length, and updates its
    /// reminder.
    private func move(_ event: Event, byMinutes minutes: Int) {
        guard minutes != 0, !event.isGone else { return }
        event.move(byMinutes: minutes)
        EventStore.saveChanges(to: event, in: modelContext)
    }
}

/// The day shown, with arrows either side. Tap the date to pick another.
private struct DateHeader: View {
    let day: Date
    let today: Date
    let weddingDay: Date?
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onPick: () -> Void

    var body: some View {
        HStack {
            Button("Previous Day", systemImage: "chevron.left", action: onPrevious)
                .labelStyle(.iconOnly)

            Spacer()

            Button(action: onPick) {
                VStack(spacing: 2) {
                    Text(EventFormatting.dayText(day))
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(ScheduleFormatting.relativeDayText(day: day, today: today, weddingDay: weddingDay))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Double-tap to pick a date")

            Spacer()

            Button("Next Day", systemImage: "chevron.right", action: onNext)
                .labelStyle(.iconOnly)
        }
        .font(.title3)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

/// A calendar to jump to any day.
private struct DatePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Date
    let onPick: (Date) -> Void

    init(day: Date, onPick: @escaping (Date) -> Void) {
        _selection = State(initialValue: day)
        self.onPick = onPick
    }

    var body: some View {
        NavigationStack {
            DatePicker("Date", selection: $selection, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .padding()
                .navigationTitle("Go to Date")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Go") {
                            onPick(selection)
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

#Preview {
    ScheduleScreen()
        .modelContainer(PreviewData.container)
}
