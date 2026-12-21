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
        draft.apply(to: checklist, vendors: [], events: [])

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

    @Test func switchingTimeOffAgainIsNotAChange() throws {
        var draft = ChecklistDraft()
        draft.title = "Test"
        draft.addDate()
        let original = draft

        draft.hasTime = true
        draft.time = try #require(Calendar.current.date(bySettingHour: 18, minute: 0, second: 0, of: .now))
        #expect(draft != original)

        draft.hasTime = false
        #expect(draft == original)
    }

    @Test func removingTheDateClearsTimeAndReminder() {
        var draft = ChecklistDraft()
        draft.addDate()
        draft.hasTime = true
        draft.remind = true
        draft.removeDate()

        let checklist = Checklist(title: "Test")
        draft.title = "Test"
        draft.apply(to: checklist, vendors: [], events: [])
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

    @Test func reminderWithNoTimeIsAtTheStartOfTheDay() throws {
        // SRS R7.2d and test T-R7 step 7: shown as 00:00 on that date.
        let checklist = Checklist(title: "Pay vendors")
        checklist.dueDayText = "2027-04-10"
        #expect(ChecklistFormatting.reminderText(for: checklist) == nil)

        checklist.remind = true
        let midnight = try #require(DayText.date(from: "2027-04-10"))
        #expect(checklist.dueDate == midnight)
        #expect(ChecklistFormatting.reminderText(for: checklist) == ChecklistFormatting.reminderText(at: midnight))
        let midnightText = midnight.formatted(date: .omitted, time: .shortened)
        #expect(ChecklistFormatting.reminderText(for: checklist)?.hasSuffix(" at \(midnightText)") == true)
    }
}

@MainActor
struct VendorTests {
    private let container: ModelContainer

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    @Test func draftRoundTrips() {
        let vendor = Vendor(name: "Old")
        var draft = VendorDraft(vendor: vendor)
        draft.name = "  Golden Hour  "
        draft.emoji = "📷"
        draft.phone = " 555-0100 "
        draft.isTextable = true
        draft.email = "hello@example.com"
        draft.address = "1 Main St"
        draft.notes = "Deposit paid"
        draft.apply(to: vendor, checklists: [], events: [])

        #expect(vendor.name == "Golden Hour")
        #expect(vendor.phone == "555-0100")
        #expect(vendor.emoji == "📷")
        #expect(vendor.isTextable)
        #expect(VendorDraft(vendor: vendor).name == "Golden Hour")
    }

    @Test func onlyAPhoneNumberCanReceiveTexts() {
        // SRS R6.2d: with the number removed, there is nothing to text.
        let vendor = Vendor(name: "Florist")
        var draft = VendorDraft(vendor: vendor)
        draft.phone = "555-0107"
        draft.isTextable = true
        draft.apply(to: vendor, checklists: [], events: [])
        #expect(vendor.isTextable)

        draft.phone = "  "
        draft.apply(to: vendor, checklists: [], events: [])
        #expect(!vendor.isTextable)
    }

    @Test func nameIsRequired() {
        var draft = VendorDraft()
        #expect(!draft.isValid)
        draft.name = "   "
        #expect(!draft.isValid)
        draft.name = "Florist"
        #expect(draft.isValid)
    }

    @Test func linksWorkBothWays() throws {
        let context = container.mainContext
        let vendor = Vendor(name: "Florist")
        let flowers = Checklist(title: "Flowers")
        let cake = Checklist(title: "Cake")
        context.insert(vendor)
        context.insert(flowers)
        context.insert(cake)

        var draft = VendorDraft(vendor: vendor)
        draft.toggleLink(to: flowers)
        draft.apply(to: vendor, checklists: [flowers, cake], events: [])
        try context.save()

        #expect(vendor.checklists.map(\.title) == ["Flowers"])
        #expect(flowers.vendors.map(\.name) == ["Florist"])
        #expect(cake.vendors.isEmpty)

        // Unlinking from the checklist's side.
        var checklistDraft = ChecklistDraft(checklist: flowers)
        #expect(checklistDraft.linkedVendorIDs == [vendor.id])
        checklistDraft.toggleLink(to: vendor)
        checklistDraft.apply(to: flowers, vendors: [vendor], events: [])
        try context.save()
        #expect(vendor.checklists.isEmpty)
    }

    @Test func deletingRemovesLinks() throws {
        let context = container.mainContext
        let vendor = Vendor(name: "Florist")
        let checklist = Checklist(title: "Flowers")
        context.insert(vendor)
        context.insert(checklist)
        vendor.checklists = [checklist]
        try context.save()

        // SRS R8.4: the other item no longer shows the link.
        VendorStore.delete(vendor, in: context)
        #expect(checklist.vendors.isEmpty)
    }

    @Test(arguments: [
        ("📷", "📷"),
        ("abc📷", "📷"),
        ("💐🎂", "🎂"),
        ("✉️", "✉️"),
        ("👍🏽", "👍🏽")
    ])
    func emojiIsKept(text: String, expected: String) {
        #expect(VendorTypes.lastEmoji(in: text) == expected)
    }

    @Test(arguments: ["", "abc", "123", "#*"])
    func nonEmojiIsIgnored(text: String) {
        #expect(VendorTypes.lastEmoji(in: text) == nil)
    }
}

@MainActor
struct ContactLinksTests {
    @Test func phoneLinks() {
        #expect(ContactLinks.callURL(phone: "+1 (555) 010-0199")?.absoluteString == "tel:+15550100199")
        #expect(ContactLinks.textURL(phone: "555 0100")?.absoluteString == "sms:5550100")
        #expect(ContactLinks.callURL(phone: "") == nil)
        #expect(ContactLinks.callURL(phone: "call me") == nil)
        #expect(ContactLinks.callURL(phone: "+") == nil)
    }

    @Test func emailLink() {
        #expect(ContactLinks.emailURL(email: " hello@example.com ")?.absoluteString == "mailto:hello@example.com")
        #expect(ContactLinks.emailURL(email: "a?b#c@example.com")?.absoluteString == "mailto:a%3Fb%23c@example.com")
        #expect(ContactLinks.emailURL(email: "  ") == nil)
    }

    @Test func mapsLink() throws {
        let url = try #require(ContactLinks.mapsURL(address: "1 Main St, Springfield"))
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "q" }?.value
        #expect(url.host == "maps.apple.com")
        #expect(query == "1 Main St, Springfield")
        #expect(ContactLinks.mapsURL(address: "") == nil)
    }
}
