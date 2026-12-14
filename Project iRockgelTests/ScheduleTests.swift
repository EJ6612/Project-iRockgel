//
//  ScheduleTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Dates and times from saved text, e.g. "2027-04-17T09:00".
@MainActor
private func at(_ text: String) throws -> Date {
    try #require(LocalDateTimeText.date(from: text))
}

@MainActor
struct LocalDateTimeTextTests {
    @Test func savedTextRoundTrips() throws {
        let date = try at("2027-04-17T15:05")
        #expect(LocalDateTimeText.text(from: date) == "2027-04-17T15:05")
    }

    @Test func readsTheTimeOfDay() throws {
        let date = try at("2027-04-17T23:59")
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        #expect(time.hour == 23)
        #expect(time.minute == 59)
    }

    @Test(arguments: ["", "2027-04-17", "2027-04-17T", "2027-04-17T24:00", "2027-04-17T12:60", "T12:00"])
    func rejectsInvalidText(_ text: String) {
        #expect(LocalDateTimeText.date(from: text) == nil)
    }
}

/// The day view's layout, ported from the Android app's tests.
@MainActor
struct DayLayoutTests {
    private let container: ModelContainer
    private let day: Date

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        day = try #require(DayText.date(from: "2027-04-17"))
    }

    /// An event on the test day, from "09:00" to "10:00" and so on. An end
    /// with a day, such as "2027-04-18T02:00", can be on another day.
    private func event(_ title: String, _ start: String, _ end: String) throws -> Event {
        func date(_ text: String) throws -> Date {
            try at(text.contains("T") ? text : "2027-04-17T\(text)")
        }
        let event = Event(title: title, start: try date(start), end: try date(end))
        container.mainContext.insert(event)
        return event
    }

    private func checklist(_ title: String, day dayText: String = "2027-04-17", minutes: Int?) -> Checklist {
        let checklist = Checklist(title: title)
        container.mainContext.insert(checklist)
        checklist.dueDayText = dayText
        checklist.dueTimeMinutes = minutes
        checklist.remind = true
        return checklist
    }

    private func placement(
        _ title: String,
        in schedule: DaySchedule
    ) throws -> DayLayout.Placement<Event> {
        try #require(schedule.placements.first { $0.item.title == title })
    }

    @Test func eventsOnOtherDaysAreNotShown() throws {
        let otherDay = try event("Other", "2027-04-18T09:00", "2027-04-18T10:00")
        let schedule = DaySchedule(day: day, events: [otherDay], checklists: [])
        #expect(schedule.placements.isEmpty)
        #expect(schedule.allDayEvents.isEmpty)
    }

    @Test func separateEventsEachUseFullWidth() throws {
        let schedule = DaySchedule(
            day: day,
            events: [try event("a", "09:00", "10:00"), try event("b", "10:00", "11:00")],
            checklists: []
        )
        let a = try placement("a", in: schedule)
        #expect(a.columnCount == 1)
        #expect(try placement("b", in: schedule).columnCount == 1)
        #expect(a.startMinute == 9 * 60)
        #expect(a.endMinute == 10 * 60)
    }

    @Test func overlappingEventsSplitIntoColumns() throws {
        let schedule = DaySchedule(
            day: day,
            events: [try event("a", "09:00", "10:00"), try event("b", "09:30", "10:30")],
            checklists: []
        )
        let a = try placement("a", in: schedule)
        let b = try placement("b", in: schedule)
        #expect(a.columnCount == 2)
        #expect(b.columnCount == 2)
        #expect(a.column == 0)
        #expect(b.column == 1)
    }

    @Test func threeEventsOverlappingAtOnceUseThreeColumns() throws {
        let schedule = DaySchedule(
            day: day,
            events: [
                try event("a", "09:00", "12:00"),
                try event("b", "09:30", "12:00"),
                try event("c", "10:00", "12:00")
            ],
            checklists: []
        )
        #expect(schedule.placements.allSatisfy { $0.columnCount == 3 })
        #expect(Set(schedule.placements.map(\.column)) == [0, 1, 2])
    }

    @Test func freedColumnIsReusedWithinAGroup() throws {
        // a overlaps b, b overlaps c, but a ends before c starts, so c can
        // go back into a's column: 2 columns, not 3.
        let schedule = DaySchedule(
            day: day,
            events: [
                try event("a", "09:00", "10:00"),
                try event("b", "09:30", "11:00"),
                try event("c", "10:00", "11:00")
            ],
            checklists: []
        )
        #expect(schedule.placements.allSatisfy { $0.columnCount == 2 })
        #expect(try placement("c", in: schedule).column == 0)
    }

    @Test func shortEventsAreTreatedAsTallerWhenCheckingOverlap() throws {
        // a is only 5 minutes, but drawn 15 minutes tall, so it would
        // cover b if they shared a column.
        let schedule = DaySchedule(
            day: day,
            events: [try event("a", "09:00", "09:05"), try event("b", "09:10", "10:00")],
            checklists: []
        )
        #expect(try placement("a", in: schedule).columnCount == 2)
    }

    @Test func fifteenMinuteEventFollowedStraightAwayKeepsTheFullWidth() throws {
        // SRS Table 4.5: First dance (19:00–19:15), then Reception party.
        let schedule = DaySchedule(
            day: day,
            events: [try event("dance", "19:00", "19:15"), try event("party", "19:15", "2027-04-18T00:30")],
            checklists: []
        )
        #expect(try placement("dance", in: schedule).columnCount == 1)
        #expect(try placement("party", in: schedule).columnCount == 1)
    }

    @Test func eventIntoNextDayIsCutAtMidnight() throws {
        let party = try event("party", "22:00", "2027-04-18T02:00")
        let nextDay = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))

        let firstDay = DaySchedule(day: day, events: [party], checklists: [])
        #expect(try placement("party", in: firstDay).startMinute == 22 * 60)
        #expect(try placement("party", in: firstDay).endMinute == DayLayout.minutesPerDay)

        let secondDay = DaySchedule(day: nextDay, events: [party], checklists: [])
        #expect(try placement("party", in: secondDay).startMinute == 0)
        #expect(try placement("party", in: secondDay).endMinute == 2 * 60)
    }

    @Test func fullyCoveredDayShowsAnAllDayBarInstead() throws {
        let threeDays = try event("trip", "2027-04-16T18:00", "2027-04-18T10:00")

        let middleDay = DaySchedule(day: day, events: [threeDays], checklists: [])
        #expect(middleDay.allDayEvents.map(\.title) == ["trip"])
        #expect(middleDay.placements.isEmpty)

        let firstDay = try #require(Calendar.current.date(byAdding: .day, value: -1, to: day))
        let first = DaySchedule(day: firstDay, events: [threeDays], checklists: [])
        #expect(first.allDayEvents.isEmpty)
        #expect(first.placements.count == 1)
    }

    @Test func checklistWithTimeIsPlacedAtThatTime() throws {
        let schedule = DaySchedule(day: day, events: [], checklists: [checklist("florist", minutes: 8 * 60 + 15)])
        let marker = try #require(schedule.checklistMarkers.first)
        #expect(marker.checklist.title == "florist")
        #expect(marker.minute == 8 * 60 + 15)
        #expect(schedule.placements.isEmpty)
        #expect(schedule.untimedChecklists.isEmpty)
    }

    @Test func checklistWithADateButNoReminderIsShown() {
        // SRS R4.12: every checklist with a date shows on that day.
        let quiet = checklist("quiet", minutes: 600)
        quiet.remind = false
        let schedule = DaySchedule(day: day, events: [], checklists: [quiet])
        #expect(schedule.checklistMarkers.map(\.checklist.title) == ["quiet"])
    }

    @Test func checklistWithoutTimeStaysAboveTheGrid() {
        let untimed = checklist("untimed", minutes: nil)
        let schedule = DaySchedule(day: day, events: [], checklists: [untimed])
        #expect(schedule.untimedChecklists.map(\.title) == ["untimed"])
        #expect(schedule.placements.isEmpty)
        #expect(schedule.checklistMarkers.isEmpty)
    }

    @Test func checklistDoesNotNarrowAnEventAtTheSameTime() throws {
        // SRS Table 4.5: Dinner keeps the full width with Hand to the DJ
        // due at 18:00.
        let schedule = DaySchedule(
            day: day,
            events: [try event("dinner", "17:30", "19:00")],
            checklists: [checklist("dj", minutes: 18 * 60)]
        )
        #expect(try placement("dinner", in: schedule).columnCount == 1)
        #expect(schedule.checklistMarkers.map(\.minute) == [18 * 60])
    }

    @Test func checklistsOnOtherDaysAreNotShown() {
        let schedule = DaySchedule(
            day: day,
            events: [],
            checklists: [checklist("later", day: "2027-04-18", minutes: 600), checklist("x", day: "2027-04-18", minutes: nil)]
        )
        #expect(schedule.placements.isEmpty)
        #expect(schedule.untimedChecklists.isEmpty)
        #expect(schedule.checklistMarkers.isEmpty)
    }

    @Test func firstMinuteIsTheEarliestStart() throws {
        let schedule = DaySchedule(
            day: day,
            events: [try event("b", "13:00", "14:00"), try event("a", "07:30", "08:00")],
            checklists: []
        )
        #expect(schedule.firstMinute == 7 * 60 + 30)
        #expect(DaySchedule(day: day, events: [], checklists: []).firstMinute == nil)
    }

    @Test func dragsMoveInFifteenMinuteSteps() {
        // SRS R4.7.
        #expect(DayLayout.steppedMinutes(0) == 0)
        #expect(DayLayout.steppedMinutes(7.4) == 0)
        #expect(DayLayout.steppedMinutes(7.6) == 15)
        #expect(DayLayout.steppedMinutes(-29) == -30)
        #expect(DayLayout.steppedMinutes(-37) == -30)
        #expect(DayLayout.steppedMinutes(13) == 15)
    }

    @Test func tappingTheDayViewStartsANewEventOnTheQuarterHour() throws {
        #expect(DayLayout.newEventStart(atMinute: 9 * 60 + 14) == 9 * 60)
        #expect(DayLayout.newEventStart(atMinute: 9 * 60 + 15) == 9 * 60 + 15)
        #expect(DayLayout.newEventStart(atMinute: -3) == 0)
        #expect(DayLayout.newEventStart(atMinute: DayLayout.minutesPerDay + 5) == DayLayout.minutesPerDay - 15)

        let draft = EventDraft(day: day, startMinute: 14 * 60 + 30)
        #expect(LocalDateTimeText.text(from: draft.start) == "2027-04-17T14:30")
        #expect(LocalDateTimeText.text(from: draft.end) == "2027-04-17T15:30")
    }

    /// The demo wedding's events and timed checklists (SRS Table 4.1 and
    /// 4.4), for checking the day view against SRS Table 4.5.
    private func demoWedding() throws -> (events: [Event], checklists: [Checklist]) {
        let events = [
            try event("E1", "2027-04-16T17:00", "2027-04-16T18:00"),
            try event("E2", "2027-04-16T18:30", "2027-04-16T20:30"),
            try event("E3", "2027-04-16T14:00", "2027-04-18T11:00"),
            try event("E4", "09:00", "11:00"),
            try event("E5", "10:00", "11:00"),
            try event("E6", "15:00", "15:30"),
            try event("E7", "15:45", "16:30"),
            try event("E8", "15:30", "16:30"),
            try event("E9", "17:30", "19:00"),
            try event("E10", "19:00", "19:15"),
            try event("E11", "19:15", "2027-04-18T00:30"),
            try event("E12", "2027-04-18T00:30", "2027-04-18T01:30")
        ]
        let checklists = [
            checklist("C1", day: "2027-04-16", minutes: 20 * 60),
            checklist("C2", day: "2027-04-17", minutes: 18 * 60),
            checklist("C3", day: "2027-04-10", minutes: nil)
        ]
        return (events, checklists)
    }

    @Test func demoWeddingMatchesTheExpectedDayViews() throws {
        let demo = try demoWedding()
        func schedule(_ dayText: String) throws -> DaySchedule {
            DaySchedule(day: try #require(DayText.date(from: dayText)), events: demo.events, checklists: demo.checklists)
        }
        func columns(_ title: String, _ schedule: DaySchedule) throws -> Int {
            try placement(title, in: schedule).columnCount
        }

        // Sat 10 Apr: C3 on the day, with no time.
        let tenth = try schedule("2027-04-10")
        #expect(tenth.untimedChecklists.map(\.title) == ["C3"])
        #expect(tenth.placements.isEmpty)

        // Fri 16 Apr: E3 from 14:00 to the end of the day; E1 and E2 each
        // share the width with it in two columns. C1 at 20:00.
        let friday = try schedule("2027-04-16")
        let e3 = try placement("E3", in: friday)
        #expect(e3.startMinute == 14 * 60)
        #expect(e3.endMinute == DayLayout.minutesPerDay)
        #expect(try columns("E1", friday) == 2)
        #expect(try columns("E2", friday) == 2)
        #expect(try columns("E3", friday) == 2)
        #expect(friday.checklistMarkers.map(\.checklist.title) == ["C1"])
        #expect(friday.checklistMarkers.map(\.minute) == [20 * 60])

        // Sat 17 Apr: a sticky E3; E4 and E5 side by side; E6 full width;
        // E7 and E8 side by side; E9 and E10 full width; E11 from 19:15 to
        // the end of the day. C2 at 18:00.
        let saturday = try schedule("2027-04-17")
        #expect(saturday.allDayEvents.map(\.title) == ["E3"])
        #expect(try columns("E4", saturday) == 2)
        #expect(try columns("E5", saturday) == 2)
        #expect(try columns("E6", saturday) == 1)
        #expect(try columns("E7", saturday) == 2)
        #expect(try columns("E8", saturday) == 2)
        #expect(try columns("E9", saturday) == 1)
        #expect(try columns("E10", saturday) == 1)
        #expect(try columns("E11", saturday) == 1)
        let e11 = try placement("E11", in: saturday)
        #expect(e11.startMinute == 19 * 60 + 15)
        #expect(e11.endMinute == DayLayout.minutesPerDay)
        #expect(saturday.checklistMarkers.map(\.minute) == [18 * 60])

        // Sun 18 Apr: E3 from 00:00 to 11:00; E11 (to 00:30) and E12
        // (00:30–01:30) each share the width with E3 in two columns.
        let sunday = try schedule("2027-04-18")
        let sundayE3 = try placement("E3", in: sunday)
        #expect(sundayE3.startMinute == 0)
        #expect(sundayE3.endMinute == 11 * 60)
        #expect(try columns("E3", sunday) == 2)
        #expect(try columns("E11", sunday) == 2)
        #expect(try columns("E12", sunday) == 2)
        #expect(try placement("E11", in: sunday).endMinute == 30)
        #expect(sunday.allDayEvents.isEmpty)
    }
}

@MainActor
struct EventTests {
    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    @Test func movingKeepsTheLength() throws {
        let event = Event(title: "Ceremony", start: try at("2027-04-17T14:00"), end: try at("2027-04-17T15:30"))
        container.mainContext.insert(event)

        event.move(byMinutes: 45)
        #expect(event.startText == "2027-04-17T14:45")
        #expect(event.endText == "2027-04-17T16:15")

        event.move(byDays: -1)
        #expect(event.startText == "2027-04-16T14:45")
        #expect(event.endText == "2027-04-16T16:15")
    }

    @Test func reminderDateIsBeforeTheStart() throws {
        let event = Event(title: "Ceremony", start: try at("2027-04-17T14:00"), end: try at("2027-04-17T15:00"))
        container.mainContext.insert(event)
        #expect(event.reminderDate == nil)

        event.reminderMinutesBefore = 30
        let halfHourBefore = try at("2027-04-17T13:30")
        #expect(event.reminderDate == halfHourBefore)

        let custom = try at("2027-04-16T20:00")
        event.customReminderAt = custom
        #expect(event.reminderDate == custom)
    }

    @Test func draftKeepsTheLengthWhenTheStartChanges() throws {
        var draft = EventDraft(day: try #require(DayText.date(from: "2027-04-17")))
        #expect(LocalDateTimeText.text(from: draft.start) == "2027-04-17T09:00")
        #expect(LocalDateTimeText.text(from: draft.end) == "2027-04-17T10:00")

        draft.start = try at("2027-04-17T14:00")
        #expect(LocalDateTimeText.text(from: draft.end) == "2027-04-17T15:00")
    }

    @Test func draftEndMustBeAfterTheStart() throws {
        // SRS R3.2b and test T-R3 step 5.
        var draft = EventDraft(day: try #require(DayText.date(from: "2027-04-17")))
        draft.title = "Toasts"
        draft.start = try at("2027-04-17T19:15")
        #expect(draft.isValid)
        #expect(draft.timeProblem == nil)

        draft.end = try at("2027-04-17T19:00")
        #expect(!draft.endIsValid)
        #expect(!draft.isValid)
        #expect(draft.timeProblem != nil)

        draft.end = draft.start
        #expect(!draft.endIsValid)

        draft.end = try at("2027-04-17T19:30")
        #expect(draft.isValid)
    }

    @Test func draftNeedsATitle() throws {
        var draft = EventDraft(day: .now)
        #expect(!draft.isValid)
        draft.title = "  "
        #expect(!draft.isValid)
        draft.title = "Ceremony"
        #expect(draft.isValid)
    }

    @Test func draftRoundTrips() throws {
        let context = container.mainContext
        let vendor = Vendor(name: "Florist")
        let checklist = Checklist(title: "Flowers")
        let category = EventCategory(id: "starter_ceremony", name: "Ceremony", colorARGB: 0xFFF06292, emoji: "💍")
        context.insert(vendor)
        context.insert(checklist)
        context.insert(category)

        var draft = EventDraft(day: try #require(DayText.date(from: "2027-04-17")))
        draft.title = " Ceremony "
        draft.categoryID = category.id
        draft.chooseReminder(minutesBefore: 15)
        draft.location = "Chapel"
        draft.toggleLink(to: vendor)
        draft.toggleLink(to: checklist)

        let event = Event(title: "", start: draft.start, end: draft.end)
        context.insert(event)
        draft.apply(to: event, categories: [category], vendors: [vendor], checklists: [checklist])

        #expect(event.title == "Ceremony")
        #expect(event.category?.id == category.id)
        #expect(event.reminderMinutesBefore == 15)
        #expect(event.customReminderAt == nil)
        #expect(vendor.events.map(\.id) == [event.id])
        #expect(checklist.events.map(\.id) == [event.id])

        // Reopening the saved event gives the same draft, so no unsaved
        // changes.
        var expected = draft
        expected.title = "Ceremony"
        #expect(EventDraft(event: event) == expected)
    }

    @Test func customReminderReplacesMinutes() {
        var draft = EventDraft(day: .now)
        draft.chooseReminder(minutesBefore: 30)
        draft.chooseCustomReminder()
        #expect(draft.reminderMinutesBefore == nil)
        #expect(draft.customReminderAt != nil)

        draft.chooseReminder(minutesBefore: nil)
        #expect(draft.customReminderAt == nil)
        #expect(draft.reminderDate == nil)
    }

    @Test func eventWithNoCategoryShowsAsOther() throws {
        let event = Event(title: "Lunch", start: .now, end: .now)
        container.mainContext.insert(event)
        #expect(event.categoryID == EventCategory.otherID)
        #expect(event.categoryStyle(other: nil) == .otherDefault)
    }

    @Test func deletingACategoryMovesItsEventsToOther() throws {
        let context = container.mainContext
        let category = EventCategory(name: "Brunch", colorARGB: 0xFFE57373, emoji: "🥞")
        let event = Event(title: "Brunch", start: .now, end: .now)
        context.insert(category)
        context.insert(event)
        event.category = category
        try context.save()

        CategoryStore.delete(category, in: context)
        #expect(event.categoryID == EventCategory.otherID)
    }

    @Test func otherCategoryCannotBeDeleted() throws {
        let context = container.mainContext
        let other = EventCategory(style: .otherDefault)
        context.insert(other)
        try context.save()

        CategoryStore.delete(other, in: context)
        #expect(!other.isGone)
    }

    @Test func seedingAddsOtherAndStartersOnce() throws {
        let context = container.mainContext
        let defaults = try #require(UserDefaults(suiteName: "SeedTest-\(UUID().uuidString)"))

        CategorySeeder.seedIfNeeded(in: context, defaults: defaults)
        var categories = try context.fetch(FetchDescriptor<EventCategory>())
        #expect(categories.count == CategorySeeder.starters.count + 1)
        #expect(categories.other != nil)

        // A deleted starter doesn't come back.
        let ceremony = try #require(categories.first { $0.id == "starter_ceremony" })
        CategoryStore.delete(ceremony, in: context)
        CategorySeeder.seedIfNeeded(in: context, defaults: defaults)
        categories = try context.fetch(FetchDescriptor<EventCategory>())
        #expect(categories.count == CategorySeeder.starters.count)
    }

    @Test func otherIsListedLast() {
        let categories = [
            EventCategory(style: .otherDefault),
            EventCategory(name: "Meal", colorARGB: 0, emoji: "🍽️"),
            EventCategory(name: "Ceremony", colorARGB: 0, emoji: "💍")
        ]
        #expect(categories.sortedForDisplay.map(\.name) == ["Ceremony", "Meal", "Other"])
    }

    @Test func weddingDayChangeMovesEventsAndCustomReminders() throws {
        let context = container.mainContext
        let oldDay = try #require(DayText.date(from: "2027-04-17"))
        let newDay = try #require(DayText.date(from: "2027-05-01"))

        let ceremony = Event(title: "Ceremony", start: try at("2027-04-17T14:00"), end: try at("2027-04-17T15:00"))
        ceremony.customReminderAt = try at("2027-04-16T20:00")
        let rehearsal = Event(title: "Rehearsal", start: try at("2027-04-16T18:00"), end: try at("2027-04-16T19:00"))
        context.insert(ceremony)
        context.insert(rehearsal)

        let affected = WeddingDayChange.events(startingOn: oldDay, in: [ceremony, rehearsal])
        #expect(affected.map(\.title) == ["Ceremony"])

        WeddingDayChange.move(affected, from: oldDay, to: newDay)
        #expect(ceremony.startText == "2027-05-01T14:00")
        #expect(ceremony.endText == "2027-05-01T15:00")
        #expect(ceremony.customReminderText == "2027-04-30T20:00")
        #expect(rehearsal.startText == "2027-04-16T18:00")
    }
}

@MainActor
struct ScheduleFormattingTests {
    private let today: Date

    init() throws {
        today = try #require(DayText.date(from: "2027-04-10"))
    }

    @Test func countdownTitle() throws {
        func title(_ text: String?) -> String {
            ScheduleFormatting.countdownTitle(weddingDay: text.flatMap(DayText.date(from:)), today: today)
        }
        #expect(title(nil) == "Schedule")
        #expect(title("2027-04-17") == "7 days to go")
        #expect(title("2027-04-11") == "1 day to go")
        #expect(title("2027-04-10") == "Today's the day!")
        #expect(title("2027-04-09") == "1 day since the wedding")
        #expect(title("2027-04-07") == "3 days since the wedding")
    }

    @Test func relativeDayText() throws {
        let wedding = DayText.date(from: "2027-04-17")
        func text(_ dayText: String) throws -> String {
            ScheduleFormatting.relativeDayText(
                day: try #require(DayText.date(from: dayText)),
                today: today,
                weddingDay: wedding
            )
        }
        #expect(try text("2027-04-10") == "Today")
        #expect(try text("2027-04-11") == "Tomorrow")
        #expect(try text("2027-04-09") == "Yesterday")
        #expect(try text("2027-04-15") == "In 5 days")
        #expect(try text("2027-04-05") == "5 days ago")
        #expect(try text("2027-04-17") == "Wedding day")
    }

    @Test func reminderChoiceText() {
        #expect(EventFormatting.reminderText(minutesBefore: nil) == "No reminder")
        #expect(EventFormatting.reminderText(minutesBefore: 0) == "At start time")
        #expect(EventFormatting.reminderText(minutesBefore: 15) == "15 minutes before")
        #expect(EventFormatting.reminderText(minutesBefore: 60) == "1 hour before")
        #expect(EventFormatting.reminderText(minutesBefore: 120) == "2 hours before")
        #expect(EventFormatting.reminderText(minutesBefore: 1440) == "1 day before")
    }

    @Test func timingShowsDaysLater() throws {
        let text = EventFormatting.timingText(start: try at("2027-04-17T22:00"), end: try at("2027-04-18T01:00"))
        #expect(text.hasSuffix("(+1)"))
        let sameDay = EventFormatting.timingText(start: try at("2027-04-17T09:00"), end: try at("2027-04-17T10:00"))
        #expect(!sameDay.contains("(+"))
    }

    @Test func reminderText() throws {
        // SRS R9.2 and test T-R9 step 1.
        let start = try at("2027-04-17T14:00")
        let time = start.formatted(date: .omitted, time: .shortened)
        #expect(EventFormatting.reminderTitle(emoji: "💍", title: "Test event") == "💍 Test event")
        #expect(EventFormatting.reminderBody(start: start, location: "") == "Starts at \(time)")
        #expect(
            EventFormatting.reminderBody(start: start, location: " Lakeside Chapel ")
                == "Starts at \(time) at Lakeside Chapel"
        )
    }

    @Test func checklistReminderText() {
        // SRS R9.3 and test T-R9 step 3.
        #expect(ChecklistReminders.bodyText(itemsLeft: 2) == "2 items left")
        #expect(ChecklistReminders.bodyText(itemsLeft: 1) == "1 item left")
        #expect(ChecklistReminders.bodyText(itemsLeft: 0) == "0 items left")
    }

    @Test func tappedReminderNamesItsItem() {
        // SRS R9.4.
        let router = ReminderRouter()
        let id = UUID()
        router.open(eventID: id.uuidString, checklistID: nil)
        #expect(router.pending == .event(id))
        router.open(eventID: nil, checklistID: id.uuidString)
        #expect(router.pending == .checklist(id))
        router.pending = nil
        router.open(eventID: "not an id", checklistID: nil)
        #expect(router.pending == nil)
    }

    @Test func lightColoursGetDarkText() {
        #expect(ColorMath.isLight(argb: 0xFFFFD54F))  // Amber
        #expect(ColorMath.isLight(argb: 0xFFFFFFFF))
        #expect(!ColorMath.isLight(argb: 0xFF000000))
    }
}
