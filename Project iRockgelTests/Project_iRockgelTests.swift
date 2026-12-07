//
//  Project_iRockgelTests.swift
//  Project iRockgelTests
//
//  Created by Elijah Dodge on 12/7/26.
//

import Foundation
import Testing
@testable import Project_iRockgel

/// The app's code runs on the main actor by default, so the tests do too.
@MainActor
struct WeddingDateTextTests {
    @Test func savedTextRoundTrips() throws {
        let date = try #require(WeddingDateText.date(from: "2027-04-17"))
        #expect(WeddingDateText.text(from: date) == "2027-04-17")
    }

    @Test func parsedDateIsStartOfDay() throws {
        let date = try #require(WeddingDateText.date(from: "2027-04-17"))
        #expect(Calendar.current.startOfDay(for: date) == date)
    }

    @Test(arguments: ["", "not a date", "2027-4-17", "2027-02-30", "2027-13-01", "17-04-2027"])
    func rejectsInvalidText(_ text: String) {
        #expect(WeddingDateText.date(from: text) == nil)
    }

    @Test func acceptsLeapDay() {
        #expect(WeddingDateText.date(from: "2028-02-29") != nil)
        #expect(WeddingDateText.date(from: "2027-02-29") == nil)
    }
}

@MainActor
struct UserProfileTests {
    private let weddingDate = WeddingDateText.date(from: "2027-04-17")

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
