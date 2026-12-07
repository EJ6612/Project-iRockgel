//
//  Project_iRockgelTests.swift
//  Project iRockgelTests
//
//  Created by Elijah Dodge on 12/7/26.
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// The app's code runs on the main actor by default, so the tests do too.
@MainActor
struct DayTextTests {
    @Test func savedTextRoundTrips() throws {
        let date = try #require(DayText.date(from: "2027-04-17"))
        #expect(DayText.text(from: date) == "2027-04-17")
    }

    @Test func parsedDateIsStartOfDay() throws {
        let date = try #require(DayText.date(from: "2027-04-17"))
        #expect(Calendar.current.startOfDay(for: date) == date)
    }

    @Test(arguments: ["", "not a date", "2027-4-17", "2027-02-30", "2027-13-01", "17-04-2027"])
    func rejectsInvalidText(_ text: String) {
        #expect(DayText.date(from: text) == nil)
    }

    @Test func acceptsLeapDay() {
        #expect(DayText.date(from: "2028-02-29") != nil)
        #expect(DayText.date(from: "2027-02-29") == nil)
    }
}

@MainActor
struct UserProfileTests {
    private let weddingDate = DayText.date(from: "2027-04-17")

    @Test func completeNeedsBothNamesAndDate() {
        #expect(UserProfile(partnerOneName: "Alex", partnerTwoName: "Sam", weddingDate: weddingDate).isComplete)
        #expect(!UserProfile(partnerOneName: "Alex", partnerTwoName: "Sam").isComplete)
        #expect(!UserProfile(partnerOneName: "Alex", weddingDate: weddingDate).isComplete)
        #expect(!UserProfile(partnerOneName: "Alex", partnerTwoName: "   ", weddingDate: weddingDate).isComplete)
    }

    @Test func coupleNamesSkipsBlankNames() {
        #expect(UserProfile(partnerOneName: " Alex ", partnerTwoName: "Sam").coupleNames == "Alex & Sam")
        #expect(UserProfile(partnerOneName: "Alex", partnerTwoName: " ").coupleNames == "Alex")
        #expect(UserProfile().coupleNames.isEmpty)
    }

    @Test func saveAndLoadRoundTrip() throws {
        let suiteName = "UserProfileTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        UserProfile(partnerOneName: " Alex ", partnerTwoName: "Sam", weddingDate: weddingDate)
            .save(to: defaults)

        // Saved in the same form as the Android app.
        #expect(defaults.string(forKey: StorageKeys.weddingDate) == "2027-04-17")

        let loaded = UserProfile.loadSaved(from: defaults)
        #expect(loaded == UserProfile(partnerOneName: "Alex", partnerTwoName: "Sam", weddingDate: weddingDate))
    }

    @Test func loadingNothingGivesEmptyProfile() throws {
        let suiteName = "UserProfileTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(UserProfile.loadSaved(from: defaults) == UserProfile())
    }
}

@MainActor
struct DeviceDiagnosticsTests {
    private let items = [
        DiagnosticItem(key: "ios_version", label: "iOS version", value: "26.2"),
        DiagnosticItem(key: "language", label: "Language", value: "English")
    ]

    @Test func bodyListsIncludedItems() {
        let body = DeviceDiagnostics.emailBody(problemDescription: " It crashed. ", includedItems: items)
        #expect(body.contains("It crashed."))
        #expect(body.contains("iOS version: 26.2"))
        #expect(body.contains("Language: English"))
    }

    @Test func bodyWithNothingToShare() {
        let body = DeviceDiagnostics.emailBody(problemDescription: "  ", includedItems: [])
        #expect(body.contains("(not provided)"))
        #expect(!body.contains("Technical information"))
    }

    @Test func emailLinkEncodesSpecialCharacters() throws {
        let url = try #require(
            DeviceDiagnostics.emailURL(subject: "A & B", body: "line 1\nx=1+2?#")
        )
        let link = url.absoluteString
        #expect(link.hasPrefix("mailto:\(DeviceDiagnostics.emailAddress)?subject="))
        // Only the one "&" that separates subject from body is left unencoded.
        #expect(link.components(separatedBy: "&").count == 2)
        #expect(!link.contains("\n"))
        #expect(!link.contains("+"))
    }
}

@MainActor
struct ChecklistTests {
    /// A fresh in-memory store for each test. Kept as a property so it lasts
    /// as long as the test does.
    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    /// A checklist in the test's store, so item changes save.
    private func makeChecklist(items titles: [String] = []) -> Checklist {
        let checklist = Checklist(title: "Test")
        container.mainContext.insert(checklist)
        for title in titles {
            checklist.addItem(titled: title)
        }
        return checklist
    }

    @Test func itemsAreAddedAtTheBottom() throws {
        let checklist = makeChecklist(items: ["A", "B", "C"])
        #expect(checklist.sortedItems.map(\.title) == ["A", "B", "C"])
    }

    @Test func blankItemsAreIgnored() throws {
        let checklist = makeChecklist(items: ["  ", ""])
        #expect(checklist.items.isEmpty)
    }

    @Test func movingItemsRenumbersThem() throws {
        let checklist = makeChecklist(items: ["A", "B", "C"])

        checklist.moveItems(fromOffsets: IndexSet(integer: 2), toOffset: 0)
        #expect(checklist.sortedItems.map(\.title) == ["C", "A", "B"])
        #expect(checklist.sortedItems.map(\.position) == [0, 1, 2])

        // Dragging to the very bottom, as a list's onMove reports it.
        checklist.moveItems(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        #expect(checklist.sortedItems.map(\.title) == ["A", "B", "C"])

        // Several items at once.
        checklist.moveItems(fromOffsets: IndexSet([0, 2]), toOffset: 2)
        #expect(checklist.sortedItems.map(\.title) == ["B", "A", "C"])

        checklist.moveItems(fromOffsets: IndexSet(integer: 1), toOffset: 0)
        #expect(checklist.sortedItems.map(\.title) == ["A", "B", "C"])

        let first = try #require(checklist.sortedItems.first)
        checklist.move(first, by: 1)
        #expect(checklist.sortedItems.map(\.title) == ["B", "A", "C"])

        // Moving past either end does nothing.
        let top = try #require(checklist.sortedItems.first)
        checklist.move(top, by: -1)
        #expect(checklist.sortedItems.map(\.title) == ["B", "A", "C"])
    }

    @Test func togglingAndDeletingItems() throws {
        let checklist = makeChecklist(items: ["A", "B"])

        let first = try #require(checklist.sortedItems.first)
        checklist.toggle(first)
        #expect(checklist.completedCount == 1)

        checklist.delete([first])
        #expect(checklist.sortedItems.map(\.title) == ["B"])
        #expect(checklist.completedCount == 0)
    }

    @Test func dueDateUsesTheTime() throws {
        let checklist = Checklist(title: "Test")
        #expect(checklist.dueDate == nil)

        checklist.dueDayText = "2027-04-17"
        #expect(checklist.dueDate == checklist.dueDay)

        checklist.dueTimeMinutes = 15 * 60 + 30
        let dueDate = try #require(checklist.dueDate)
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: dueDate)
        #expect(parts.year == 2027 && parts.month == 4 && parts.day == 17)
        #expect(parts.hour == 15 && parts.minute == 30)
    }

    @Test func draftRoundTrips() throws {
        let checklist = Checklist(title: "Old")
        var draft = ChecklistDraft(checklist: checklist)
        draft.title = "  New title  "
        draft.dueDay = DayText.date(from: "2027-04-17")
        draft.hasTime = true
        draft.time = try #require(Calendar.current.date(bySettingHour: 8, minute: 5, second: 0, of: .now))
        draft.remind = true
        draft.apply(to: checklist)

        #expect(checklist.title == "New title")
        #expect(checklist.dueDayText == "2027-04-17")
        #expect(checklist.dueTimeMinutes == 8 * 60 + 5)
        #expect(checklist.remind)

        // Reading it back gives the same choices.
        let reloaded = ChecklistDraft(checklist: checklist)
        #expect(reloaded.title == "New title")
        #expect(reloaded.dueDay == draft.dueDay)
        #expect(reloaded.timeMinutes == draft.timeMinutes)
        #expect(reloaded.remind)
    }

    @Test func removingTheDateClearsTimeAndReminder() {
        var draft = ChecklistDraft()
        draft.addDate()
        draft.hasTime = true
        draft.remind = true
        draft.removeDate()

        let checklist = Checklist(title: "Test")
        draft.title = "Test"
        draft.apply(to: checklist)
        #expect(checklist.dueDayText == nil)
        #expect(checklist.dueTimeMinutes == nil)
        #expect(!checklist.remind)
    }

    @Test func countdownText() throws {
        let today = try #require(DayText.date(from: "2027-04-10"))
        func countdown(_ day: String) throws -> String {
            ChecklistFormatting.countdownText(dueDay: try #require(DayText.date(from: day)), today: today)
        }
        #expect(try countdown("2027-04-10") == "Due today")
        #expect(try countdown("2027-04-11") == "Due tomorrow")
        #expect(try countdown("2027-04-22") == "12 days left")
        #expect(try countdown("2027-04-09") == "Due yesterday")
        #expect(try countdown("2027-04-07") == "3 days ago")
    }
}
