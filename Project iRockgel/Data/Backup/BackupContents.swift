//
//  BackupContents.swift
//  Project iRockgel
//

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A backup's data, checked and put into the form the app saves, ready to
/// replace everything in the app (SRS R10.2).
///
/// Everything is checked here, before anything is changed, so a backup that
/// is broken anywhere is refused as damaged and the app's data stays as it
/// was (SRS R10.4). Only Foundation, so it is tested on any platform.
struct BackupContents: Equatable {
    struct Category: Equatable {
        var id: String
        var name: String
        /// ARGB as a positive number, e.g. 0xFFE86F92, as the app saves it.
        var colorARGB: Int
        var emoji: String
    }

    struct Event: Equatable {
        var id: UUID
        var title: String
        /// e.g. "2027-04-17T15:30", to the minute.
        var startText: String
        var endText: String
        var categoryID: String
        var reminderMinutesBefore: Int?
        var customReminderText: String?
        var location: String
        var notes: String
        var vendorIDs: [UUID]
        var checklistIDs: [UUID]
    }

    struct Vendor: Equatable {
        var id: UUID
        var name: String
        var emoji: String
        var phone: String
        var isTextable: Bool
        var email: String
        var address: String
        var notes: String
        var checklistIDs: [UUID]
    }

    struct Checklist: Equatable {
        var id: UUID
        var title: String
        var dueDayText: String?
        var dueTimeMinutes: Int?
        var remind: Bool
        var items: [Item]
    }

    struct Item: Equatable {
        var id: UUID
        var title: String
        var isComplete: Bool
        var position: Int
    }

    var profile: BackupProfile
    var theme: String
    var categories: [Category]
    var events: [Event]
    var vendors: [Vendor]
    var checklists: [Checklist]
    /// Kept as they are and written back to the next backup, so a backup's
    /// wedding colours (SRS S6) survive a trip through this app.
    var weddingColours: [BackupWeddingColour]
    var accentColourID: String?

    /// Checks `data` and converts it.
    ///
    /// - Throws: `RestoreProblem.damaged` if anything in it is broken: a date
    ///   or colour that can't be read, two rows with one ID, or a link to
    ///   something that isn't in the backup.
    init(_ data: BackupData) throws {
        func check(_ condition: Bool) throws {
            if !condition { throw RestoreProblem.damaged }
        }

        // Wedding colours.
        try check(data.weddingColours.allSatisfy(\.isValidColour))
        try check(Set(data.weddingColours.map(\.id)).count == data.weddingColours.count)
        weddingColours = data.weddingColours
        accentColourID = data.settings.accentColourId
        theme = data.settings.theme

        // The profile.
        if let date = data.profile.weddingDate {
            try check(LocalText.isDay(date))
        }
        profile = data.profile

        // Categories, with the built-in "Other" added if it's missing.
        try check(Set(data.categories.map(\.id)).count == data.categories.count)
        var categories = data.categories.map {
            Category(id: $0.id, name: $0.name, colorARGB: Int(UInt32(bitPattern: $0.color)), emoji: $0.emoji)
        }
        if !categories.contains(where: { $0.id == BackupContents.otherCategoryID }) {
            categories.append(Category(id: BackupContents.otherCategoryID, name: "Other",
                                       colorARGB: 0xFF9E9E9E, emoji: "📌"))
        }
        self.categories = categories
        let categoryIDs = Set(categories.map(\.id))

        // Checklists, their items and dates.
        let checklistIDs = try BackupContents.ids(data.checklists.map(\.id))
        let itemIDs = try BackupContents.ids(data.checklistItems.map(\.id))
        var itemsByChecklist: [String: [Item]] = [:]
        for item in data.checklistItems {
            try check(checklistIDs[item.checklistId] != nil)
            let id = itemIDs[item.id]!
            itemsByChecklist[item.checklistId, default: []].append(
                Item(id: id, title: item.title, isComplete: item.checked, position: item.position)
            )
        }
        var datesByChecklist: [String: BackupChecklistDate] = [:]
        for date in data.checklistDates {
            try check(checklistIDs[date.checklistId] != nil)
            try check(datesByChecklist[date.checklistId] == nil)
            try check(LocalText.isDay(date.date))
            if let time = date.time { try check(LocalText.minutes(fromTime: time) != nil) }
            datesByChecklist[date.checklistId] = date
        }
        checklists = data.checklists.map { checklist in
            let date = datesByChecklist[checklist.id]
            return Checklist(
                id: checklistIDs[checklist.id]!,
                title: checklist.title,
                dueDayText: date?.date,
                dueTimeMinutes: date?.time.flatMap(LocalText.minutes(fromTime:)),
                remind: date?.remind ?? false,
                items: itemsByChecklist[checklist.id] ?? []
            )
        }

        // Vendors and their checklists.
        let vendorIDs = try BackupContents.ids(data.vendors.map(\.id))
        var vendorChecklists: [String: [UUID]] = [:]
        for link in Set(data.vendorChecklistLinks) {
            try check(vendorIDs[link.vendorId] != nil)
            guard let checklistID = checklistIDs[link.checklistId] else { throw RestoreProblem.damaged }
            vendorChecklists[link.vendorId, default: []].append(checklistID)
        }
        vendors = data.vendors.map { vendor in
            Vendor(
                id: vendorIDs[vendor.id]!, name: vendor.name, emoji: vendor.emoji, phone: vendor.phone,
                isTextable: vendor.textable, email: vendor.email, address: vendor.address,
                notes: vendor.notes, checklistIDs: vendorChecklists[vendor.id] ?? []
            )
        }

        // Events and their links.
        let eventIDs = try BackupContents.ids(data.events.map(\.id))
        var eventVendors: [String: [UUID]] = [:]
        for link in Set(data.eventVendorLinks) {
            try check(eventIDs[link.eventId] != nil)
            guard let vendorID = vendorIDs[link.vendorId] else { throw RestoreProblem.damaged }
            eventVendors[link.eventId, default: []].append(vendorID)
        }
        var eventChecklists: [String: [UUID]] = [:]
        for link in Set(data.eventChecklistLinks) {
            try check(eventIDs[link.eventId] != nil)
            guard let checklistID = checklistIDs[link.checklistId] else { throw RestoreProblem.damaged }
            eventChecklists[link.eventId, default: []].append(checklistID)
        }
        events = try data.events.map { event in
            guard let start = LocalText.minuteDateTime(event.start),
                  let end = LocalText.minuteDateTime(event.end)
            else { throw RestoreProblem.damaged }
            var custom: String?
            if let text = event.customReminderAt {
                guard let parsed = LocalText.minuteDateTime(text) else { throw RestoreProblem.damaged }
                custom = parsed
            }
            return Event(
                id: eventIDs[event.id]!, title: event.title, startText: start, endText: end,
                // An event whose category is missing moves to "Other".
                categoryID: categoryIDs.contains(event.categoryId) ? event.categoryId : BackupContents.otherCategoryID,
                reminderMinutesBefore: event.reminderMinutesBefore, customReminderText: custom,
                location: event.location, notes: event.notes,
                vendorIDs: eventVendors[event.id] ?? [], checklistIDs: eventChecklists[event.id] ?? []
            )
        }
    }

    /// The ID of the built-in "Other" category, the same as `EventCategory.otherID`.
    static let otherCategoryID = "other"

    /// Each backup ID as the app's UUID, refusing duplicates.
    private static func ids(_ texts: [String]) throws -> [String: UUID] {
        var result: [String: UUID] = [:]
        var seen = Set<UUID>()
        for text in texts {
            let id = BackupID.uuid(from: text)
            guard result[text] == nil, seen.insert(id).inserted else { throw RestoreProblem.damaged }
            result[text] = id
        }
        return result
    }
}

/// IDs in backups are text, usually UUIDs. The app saves events, vendors,
/// checklists and items under UUIDs.
enum BackupID {
    /// The text for an app ID: lower case, as Android writes UUIDs.
    static func text(_ id: UUID) -> String {
        id.uuidString.lowercased()
    }

    /// The UUID for a backup ID. An ID that isn't a UUID gets one made from
    /// its text, the same every time.
    static func uuid(from text: String) -> UUID {
        if let id = UUID(uuidString: text) { return id }
        var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50   // version 5 style: name-based
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 4122 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}

/// Checks the ISO date and time text in backups, without a calendar or time
/// zone: a day "2027-04-17", a time "15:30" or "15:30:45", and a date-time
/// "2027-04-17T15:30".
nonisolated enum LocalText {
    static func isDay(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isASCIIDigit) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month)
        else { return false }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        return (1...days).contains(day)
    }

    /// Minutes after midnight, or nil if it isn't a time.
    static func minutes(fromTime text: String) -> Int? {
        // A fraction of a second, e.g. "15:30:45.5", is dropped.
        let whole = text.split(separator: ".", omittingEmptySubsequences: false).first ?? ""
        let parts = whole.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isASCIIDigit) }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              hour < 24, minute < 60
        else { return nil }
        if parts.count == 3 {
            // Seconds are checked and dropped.
            guard let second = Int(parts[2]), second < 60 else { return nil }
        }
        return hour * 60 + minute
    }

    /// "15:30" for 930 minutes.
    static func time(fromMinutes minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// A date-time cut to the minute, e.g. "2027-04-17T15:30" for
    /// "2027-04-17T15:30:45", or nil if it isn't one.
    static func minuteDateTime(_ text: String) -> String? {
        let parts = text.split(separator: "T", omittingEmptySubsequences: false)
        guard parts.count == 2, isDay(String(parts[0])),
              let minutes = minutes(fromTime: String(parts[1]))
        else { return nil }
        return "\(parts[0])T\(time(fromMinutes: minutes))"
    }
}

private nonisolated extension Character {
    var isASCIIDigit: Bool { ("0"..."9").contains(self) }
}
