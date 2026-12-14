//
//  LinkTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Links between events, vendors and checklists (SRS R8, test T-R8): a
/// link made on one side shows on the other, removing it from either side
/// removes it from both, and deleting an item removes its links without
/// deleting anything else (T-R8 step 7).
@MainActor
struct LinkTests {
    private let container: ModelContainer
    private var context: ModelContext { container.mainContext }

    // Part of the demo wedding (SRS Tables 4.1, 4.3 and 4.4).
    private let ceremony: Event
    private let familyPhotos: Event
    private let dinner: Event
    private let officiant: Vendor
    private let photographer: Vendor
    private let venue: Vendor
    private let kit: Checklist
    private let payVendors: Checklist
    private let packForHotel: Checklist

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let context = container.mainContext

        func at(_ text: String) throws -> Date {
            try #require(LocalDateTimeText.date(from: text))
        }
        ceremony = Event(title: "Ceremony", start: try at("2027-04-17T15:00"), end: try at("2027-04-17T15:30"))
        familyPhotos = Event(title: "Family photos", start: try at("2027-04-17T15:45"), end: try at("2027-04-17T16:30"))
        dinner = Event(title: "Dinner", start: try at("2027-04-17T17:30"), end: try at("2027-04-17T19:00"))
        officiant = Vendor(name: "Officiant")
        photographer = Vendor(name: "Photographer")
        venue = Vendor(name: "Venue")
        kit = Checklist(title: "Day-of emergency kit")
        payVendors = Checklist(title: "Pay vendors")
        packForHotel = Checklist(title: "Pack for the hotel")

        for event in [ceremony, familyPhotos, dinner] { context.insert(event) }
        for vendor in [officiant, photographer, venue] { context.insert(vendor) }
        for checklist in [kit, payVendors, packForHotel] { context.insert(checklist) }
        kit.addItem(titled: "Safety pins")
        kit.addItem(titled: "Snacks")

        ceremony.vendors = [officiant, venue]
        ceremony.checklists = [kit]
        familyPhotos.vendors = [photographer]
        dinner.vendors = [venue]
        payVendors.vendors = [officiant, photographer, venue]
        try context.save()
    }

    private func count<T: PersistentModel>(_ type: T.Type) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    @Test func eachPageListsItsLinks() {
        // T-R8 step 1.
        #expect(ceremony.sortedVendors.map(\.name) == ["Officiant", "Venue"])
        #expect(ceremony.sortedChecklists.map(\.title) == ["Day-of emergency kit"])
        #expect(venue.sortedEvents.map(\.title) == ["Ceremony", "Dinner"])
        #expect(kit.sortedEvents.map(\.title) == ["Ceremony"])
    }

    @Test func linkFromAnEventShowsOnTheVendorAndUnlinksFromTheVendor() throws {
        // T-R8 step 2: link the Photographer from Ceremony.
        var eventDraft = EventDraft(event: ceremony)
        eventDraft.toggleLink(to: photographer)
        eventDraft.apply(
            to: ceremony,
            categories: [],
            vendors: [officiant, photographer, venue],
            checklists: [kit, payVendors, packForHotel]
        )
        try context.save()
        #expect(photographer.sortedEvents.map(\.title) == ["Ceremony", "Family photos"])

        // T-R8 step 4: remove it from the Photographer's page.
        var vendorDraft = VendorDraft(vendor: photographer)
        vendorDraft.toggleLink(to: ceremony)
        vendorDraft.apply(
            to: photographer,
            checklists: [kit, payVendors, packForHotel],
            events: [ceremony, familyPhotos, dinner]
        )
        try context.save()
        #expect(!ceremony.sortedVendors.contains(photographer))
        #expect(!photographer.sortedEvents.contains(ceremony))
        // Its other links are untouched.
        #expect(photographer.sortedEvents.map(\.title) == ["Family photos"])
        #expect(photographer.sortedChecklists.map(\.title) == ["Pay vendors"])
    }

    @Test func linkFromAChecklistShowsOnTheVendorAndEvent() throws {
        // T-R8 step 5: link the Venue from Pack for the hotel.
        var draft = ChecklistDraft(checklist: packForHotel)
        draft.toggleLink(to: venue)
        draft.toggleLink(to: dinner)
        draft.apply(to: packForHotel, vendors: [officiant, photographer, venue], events: [ceremony, familyPhotos, dinner])
        try context.save()
        #expect(venue.sortedChecklists.map(\.title) == ["Pack for the hotel", "Pay vendors"])
        #expect(dinner.sortedChecklists.map(\.title) == ["Pack for the hotel"])

        // Removed from the event's side, it goes from both.
        var eventDraft = EventDraft(event: dinner)
        eventDraft.toggleLink(to: packForHotel)
        eventDraft.apply(to: dinner, categories: [], vendors: [officiant, photographer, venue], checklists: [kit, payVendors, packForHotel])
        try context.save()
        #expect(packForHotel.sortedEvents.isEmpty)
        #expect(dinner.sortedChecklists.isEmpty)
    }

    @Test func deletingAVendorRemovesOnlyItsLinks() throws {
        // T-R8 step 6.
        packForHotel.vendors = [venue]
        try context.save()

        VendorStore.delete(venue, in: context)

        #expect(ceremony.sortedVendors.map(\.name) == ["Officiant"])
        #expect(dinner.sortedVendors.isEmpty)
        #expect(payVendors.sortedVendors.map(\.name) == ["Officiant", "Photographer"])
        #expect(packForHotel.sortedVendors.isEmpty)
        #expect(try count(Event.self) == 3)
        #expect(try count(Checklist.self) == 3)
        #expect(try count(Vendor.self) == 2)
        #expect(try count(ChecklistItem.self) == 2)
    }

    @Test func deletingAnEventRemovesOnlyItsLinks() throws {
        EventStore.delete(ceremony, in: context)

        #expect(officiant.sortedEvents.isEmpty)
        #expect(venue.sortedEvents.map(\.title) == ["Dinner"])
        #expect(kit.sortedEvents.isEmpty)
        #expect(try count(Event.self) == 2)
        #expect(try count(Vendor.self) == 3)
        #expect(try count(Checklist.self) == 3)
        #expect(try count(ChecklistItem.self) == 2)
    }

    @Test func deletingAChecklistRemovesOnlyItsLinksAndItsOwnItems() throws {
        kit.vendors = [officiant]
        try context.save()

        ChecklistStore.delete(kit, in: context)

        #expect(ceremony.sortedChecklists.isEmpty)
        #expect(officiant.sortedChecklists.map(\.title) == ["Pay vendors"])
        #expect(try count(Checklist.self) == 2)
        #expect(try count(Event.self) == 3)
        #expect(try count(Vendor.self) == 3)
        // Its items go with it: they belong to the checklist, not links.
        #expect(try count(ChecklistItem.self) == 0)
    }

    @Test func deletingAnItemKeepsTheChecklistAndItsLinks() throws {
        let pins = try #require(kit.sortedItems.first)
        kit.delete([pins])

        #expect(kit.sortedItems.map(\.title) == ["Snacks"])
        #expect(kit.sortedEvents.map(\.title) == ["Ceremony"])
        #expect(try count(Checklist.self) == 3)
    }
}
