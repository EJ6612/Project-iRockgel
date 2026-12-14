//
//  BackupContents.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import UserNotifications

/// Gathers everything in the app into `BackupData` (SRS R10.1), and puts a
/// backup's contents back (SRS R10.2).
enum BackupContents {
    // MARK: Gathering

    /// Everything in the app, ready to write.
    static func collect(from context: ModelContext, defaults: UserDefaults = .standard) -> BackupData {
        var data = BackupData()

        let weddingDate = defaults.string(forKey: StorageKeys.weddingDate) ?? ""
        data.profile = BackupProfile(
            partnerOneName: defaults.string(forKey: StorageKeys.partnerOneName) ?? "",
            partnerTwoName: defaults.string(forKey: StorageKeys.partnerTwoName) ?? "",
            weddingDate: DayText.date(from: weddingDate) == nil ? nil : weddingDate
        )
        data.settings = BackupSettings(
            theme: ThemeMode(rawValue: defaults.string(forKey: StorageKeys.themeMode) ?? "")?.rawValue
                ?? ThemeMode.system.rawValue,
            accentColourId: defaults.string(forKey: StorageKeys.accentColourID)
        )

        let categories = fetchAll(EventCategory.self, in: context)
        let events = fetchAll(Event.self, in: context)
        let vendors = fetchAll(Vendor.self, in: context)
        let checklists = fetchAll(Checklist.self, in: context)
        let items = fetchAll(ChecklistItem.self, in: context)
        let colours = fetchAll(WeddingColour.self, in: context)

        data.categories = categories
            .map { BackupCategory(id: $0.id, name: $0.name, color: BackupValues.signedARGB($0.colorARGB), emoji: $0.emoji) }
            .sorted { $0.id < $1.id }

        data.events = events.map { event in
            BackupEvent(
                id: BackupValues.text(for: event.id),
                title: event.title,
                start: event.startText,
                end: event.endText,
                categoryId: event.categoryID,
                reminderMinutesBefore: event.customReminderText == nil ? event.reminderMinutesBefore : nil,
                customReminderAt: event.customReminderText,
                location: event.location,
                notes: event.notes
            )
        }
        .sorted { $0.id < $1.id }

        data.vendors = vendors.map { vendor in
            BackupVendor(
                id: BackupValues.text(for: vendor.id),
                name: vendor.name,
                emoji: vendor.emoji,
                phone: vendor.phone,
                textable: vendor.isTextable,
                email: vendor.email,
                address: vendor.address,
                notes: vendor.notes
            )
        }
        .sorted { $0.id < $1.id }

        data.checklists = checklists
            .map { BackupChecklist(id: BackupValues.text(for: $0.id), title: $0.title) }
            .sorted { $0.id < $1.id }

        data.checklistItems = items.compactMap { item in
            // An item always belongs to a checklist; one that doesn't is
            // left behind rather than making the backup damaged.
            guard let checklist = item.checklist, !checklist.isGone else { return nil }
            return BackupChecklistItem(
                id: BackupValues.text(for: item.id),
                checklistId: BackupValues.text(for: checklist.id),
                title: item.title,
                checked: item.isComplete,
                position: item.position
            )
        }
        .sorted { $0.id < $1.id }

        data.checklistDates = checklists.compactMap { checklist in
            guard let day = checklist.dueDayText, DayText.date(from: day) != nil else { return nil }
            return BackupChecklistDate(
                checklistId: BackupValues.text(for: checklist.id),
                date: day,
                time: checklist.dueTimeMinutes.map(BackupValues.timeText(minutes:)),
                remind: checklist.remind
            )
        }
        .sorted { $0.checklistId < $1.checklistId }

        var eventVendorLinks = Set<BackupEventVendorLink>()
        var eventChecklistLinks = Set<BackupEventChecklistLink>()
        for event in events {
            let eventID = BackupValues.text(for: event.id)
            for vendor in event.vendors where !vendor.isGone {
                eventVendorLinks.insert(.init(eventId: eventID, vendorId: BackupValues.text(for: vendor.id)))
            }
            for checklist in event.checklists where !checklist.isGone {
                eventChecklistLinks.insert(.init(eventId: eventID, checklistId: BackupValues.text(for: checklist.id)))
            }
        }
        var vendorChecklistLinks = Set<BackupVendorChecklistLink>()
        for vendor in vendors {
            for checklist in vendor.checklists where !checklist.isGone {
                vendorChecklistLinks.insert(
                    .init(vendorId: BackupValues.text(for: vendor.id), checklistId: BackupValues.text(for: checklist.id))
                )
            }
        }
        data.eventVendorLinks = eventVendorLinks.sorted { ($0.eventId, $0.vendorId) < ($1.eventId, $1.vendorId) }
        data.eventChecklistLinks = eventChecklistLinks.sorted { ($0.eventId, $0.checklistId) < ($1.eventId, $1.checklistId) }
        data.vendorChecklistLinks = vendorChecklistLinks.sorted { ($0.vendorId, $0.checklistId) < ($1.vendorId, $1.checklistId) }

        data.weddingColours = colours
            .sorted { ($0.position, $0.id) < ($1.position, $1.id) }
            .map {
                BackupWeddingColour(
                    id: $0.id, color: BackupValues.hex(fromARGB: $0.colorARGB), name: $0.name, position: $0.position
                )
            }

        return data
    }

    private static func fetchAll<T: PersistentModel>(_ type: T.Type, in context: ModelContext) -> [T] {
        ((try? context.fetch(FetchDescriptor<T>())) ?? []).filter { !$0.isGone }
    }

    // MARK: Restoring

    /// Replaces everything in the app with `data` (SRS R10.2).
    ///
    /// Everything in the backup is checked first; if anything doesn't fit
    /// together, or saving fails, nothing is changed.
    ///
    /// - Parameter restoreProfile: also restore the names and wedding date.
    ///   Off during setup, which shows them in the form instead.
    /// - Throws: `RestoreProblem.damaged`.
    static func restore(
        _ data: BackupData,
        into context: ModelContext,
        restoreProfile: Bool,
        defaults: UserDefaults = .standard
    ) throws {
        let plan = try RestorePlan(data)

        for event in fetchAll(Event.self, in: context) {
            context.delete(event)
        }
        for checklist in fetchAll(Checklist.self, in: context) {
            context.delete(checklist) // and its items
        }
        for item in fetchAll(ChecklistItem.self, in: context) {
            context.delete(item)
        }
        for vendor in fetchAll(Vendor.self, in: context) {
            context.delete(vendor)
        }
        for category in fetchAll(EventCategory.self, in: context) {
            context.delete(category)
        }
        for colour in fetchAll(WeddingColour.self, in: context) {
            context.delete(colour)
        }

        // "Other" always exists (SRS R5.4).
        var categories: [String: EventCategory] = [:]
        for row in plan.categories {
            let category = EventCategory(id: row.id, name: row.name, colorARGB: row.colorARGB, emoji: row.emoji)
            context.insert(category)
            categories[row.id] = category
        }
        if categories[EventCategory.otherID] == nil {
            let other = EventCategory(style: .otherDefault)
            context.insert(other)
            categories[EventCategory.otherID] = other
        }

        var vendors: [UUID: Vendor] = [:]
        for row in plan.vendors {
            let vendor = Vendor(name: row.name)
            vendor.id = row.id
            vendor.emoji = row.emoji
            vendor.phone = row.phone
            vendor.isTextable = row.textable
            vendor.email = row.email
            vendor.address = row.address
            vendor.notes = row.notes
            context.insert(vendor)
            vendors[row.id] = vendor
        }

        var checklists: [UUID: Checklist] = [:]
        for row in plan.checklists {
            let checklist = Checklist(title: row.title)
            checklist.id = row.id
            if let date = row.date {
                checklist.dueDayText = date.day
                checklist.dueTimeMinutes = date.timeMinutes
                checklist.remind = date.remind
            }
            context.insert(checklist)
            checklists[row.id] = checklist
        }

        for row in plan.items {
            let item = ChecklistItem(title: row.title, position: row.position)
            item.id = row.id
            item.isComplete = row.checked
            context.insert(item)
            item.checklist = checklists[row.checklistID]
        }

        for row in plan.events {
            let event = Event(title: row.title, start: .now, end: .now)
            event.id = row.id
            event.startText = row.start
            event.endText = row.end
            // A category that isn't in the backup means "Other".
            event.category = categories[row.categoryID] ?? categories[EventCategory.otherID]
            event.reminderMinutesBefore = row.customReminderAt == nil ? row.reminderMinutesBefore : nil
            event.customReminderText = row.customReminderAt
            event.location = row.location
            event.notes = row.notes
            context.insert(event)
            event.vendors = row.vendorIDs.compactMap { vendors[$0] }
            event.checklists = row.checklistIDs.compactMap { checklists[$0] }
        }

        for (vendorID, checklistIDs) in plan.vendorChecklists {
            vendors[vendorID]?.checklists = checklistIDs.compactMap { checklists[$0] }
        }

        for row in plan.colours {
            context.insert(WeddingColour(id: row.id, colorARGB: row.colorARGB, name: row.name, position: row.position))
        }

        do {
            try context.save()
        } catch {
            // Puts back what was there before (SRS R10.2).
            context.rollback()
            throw RestoreProblem.damaged
        }

        // The ready-made categories were part of what was replaced; one the
        // backup doesn't have mustn't come back at the next launch.
        CategorySeeder.markStartersAdded(defaults: defaults)

        if let theme = ThemeMode(rawValue: data.settings.theme) {
            defaults.set(theme.rawValue, forKey: StorageKeys.themeMode)
        }
        // An ID that isn't one of the restored colours means the usual colours.
        defaults.set(data.settings.accentColourId, forKey: StorageKeys.accentColourID)

        if restoreProfile {
            plan.profile.save(to: defaults)
        }

        rescheduleAllReminders(in: context)
    }

    /// The profile in a backup, for the setup form, or nil if its wedding
    /// date can't be read.
    static func profile(of data: BackupData) -> UserProfile? {
        try? RestorePlan.profile(from: data.profile)
    }

    /// Replaces every reminder with ones for the restored events and
    /// checklists (SRS R9).
    static func rescheduleAllReminders(in context: ModelContext) {
        UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
        for event in fetchAll(Event.self, in: context) {
            EventReminders.update(for: event)
        }
        for checklist in fetchAll(Checklist.self, in: context) {
            ChecklistReminders.update(for: checklist)
        }
    }
}

/// A backup's contents, checked and converted before anything is changed:
/// dates and times read, IDs unique, and every link and item pointing at a
/// row in the same file. Any problem makes the backup damaged (SRS R10.4).
struct RestorePlan {
    struct Category {
        let id: String
        let name: String
        let colorARGB: Int
        let emoji: String
    }

    struct Vendor {
        let id: UUID
        let name: String
        let emoji: String
        let phone: String
        let textable: Bool
        let email: String
        let address: String
        let notes: String
    }

    struct ChecklistDate {
        let day: String
        let timeMinutes: Int?
        let remind: Bool
    }

    struct Checklist {
        let id: UUID
        let title: String
        var date: ChecklistDate?
    }

    struct Item {
        let id: UUID
        let checklistID: UUID
        let title: String
        let checked: Bool
        let position: Int
    }

    struct Event {
        let id: UUID
        let title: String
        let start: String
        let end: String
        let categoryID: String
        let reminderMinutesBefore: Int?
        let customReminderAt: String?
        let location: String
        let notes: String
        var vendorIDs: [UUID] = []
        var checklistIDs: [UUID] = []
    }

    struct Colour {
        let id: String
        let colorARGB: Int
        let name: String
        let position: Int64
    }

    let profile: UserProfile
    let categories: [Category]
    let vendors: [Vendor]
    let checklists: [Checklist]
    let items: [Item]
    let events: [Event]
    /// Each vendor's linked checklists.
    let vendorChecklists: [UUID: [UUID]]
    let colours: [Colour]

    /// - Throws: `RestoreProblem.damaged` if anything doesn't fit together.
    init(_ data: BackupData) throws {
        profile = try Self.profile(from: data.profile)

        categories = data.categories.map {
            Category(id: $0.id, name: $0.name, colorARGB: BackupValues.argb(fromSigned: $0.color), emoji: $0.emoji)
        }
        try Self.requireUnique(categories.map(\.id))

        vendors = data.vendors.map {
            Vendor(
                id: BackupValues.uuid(for: $0.id), name: $0.name, emoji: $0.emoji, phone: $0.phone,
                textable: $0.textable, email: $0.email, address: $0.address, notes: $0.notes
            )
        }
        try Self.requireUnique(vendors.map(\.id))
        let vendorIDs = Set(vendors.map(\.id))

        var checklists = data.checklists.map { Checklist(id: BackupValues.uuid(for: $0.id), title: $0.title) }
        try Self.requireUnique(checklists.map(\.id))
        let checklistIndex = Dictionary(uniqueKeysWithValues: checklists.enumerated().map { ($1.id, $0) })

        // At most one date per checklist.
        try Self.requireUnique(data.checklistDates.map { BackupValues.uuid(for: $0.checklistId) })
        for row in data.checklistDates {
            guard let index = checklistIndex[BackupValues.uuid(for: row.checklistId)],
                  let day = DayText.date(from: row.date)
            else { throw RestoreProblem.damaged }
            var minutes: Int?
            if let time = row.time {
                guard let parsed = BackupValues.minutes(fromTime: time) else { throw RestoreProblem.damaged }
                minutes = parsed
            }
            checklists[index].date = ChecklistDate(day: DayText.text(from: day), timeMinutes: minutes, remind: row.remind)
        }
        self.checklists = checklists

        items = try data.checklistItems.map { row in
            let checklistID = BackupValues.uuid(for: row.checklistId)
            guard checklistIndex[checklistID] != nil else { throw RestoreProblem.damaged }
            return Item(
                id: BackupValues.uuid(for: row.id), checklistID: checklistID,
                title: row.title, checked: row.checked, position: row.position
            )
        }
        try Self.requireUnique(items.map(\.id))

        var events = try data.events.map { row in
            guard let start = LocalDateTimeText.date(from: row.start),
                  let end = LocalDateTimeText.date(from: row.end)
            else { throw RestoreProblem.damaged }
            var custom: String?
            if let text = row.customReminderAt {
                guard let date = LocalDateTimeText.date(from: text) else { throw RestoreProblem.damaged }
                custom = LocalDateTimeText.text(from: date)
            }
            return Event(
                id: BackupValues.uuid(for: row.id),
                title: row.title,
                start: LocalDateTimeText.text(from: start),
                end: LocalDateTimeText.text(from: end),
                categoryID: row.categoryId,
                reminderMinutesBefore: row.reminderMinutesBefore,
                customReminderAt: custom,
                location: row.location,
                notes: row.notes
            )
        }
        try Self.requireUnique(events.map(\.id))
        let eventIndex = Dictionary(uniqueKeysWithValues: events.enumerated().map { ($1.id, $0) })

        // Every link joins two rows in the file, once.
        try Self.requireUnique(data.eventVendorLinks)
        for link in data.eventVendorLinks {
            let vendorID = BackupValues.uuid(for: link.vendorId)
            guard let index = eventIndex[BackupValues.uuid(for: link.eventId)], vendorIDs.contains(vendorID) else {
                throw RestoreProblem.damaged
            }
            events[index].vendorIDs.append(vendorID)
        }
        try Self.requireUnique(data.eventChecklistLinks)
        for link in data.eventChecklistLinks {
            let checklistID = BackupValues.uuid(for: link.checklistId)
            guard let index = eventIndex[BackupValues.uuid(for: link.eventId)], checklistIndex[checklistID] != nil else {
                throw RestoreProblem.damaged
            }
            events[index].checklistIDs.append(checklistID)
        }
        self.events = events

        try Self.requireUnique(data.vendorChecklistLinks)
        var vendorChecklists: [UUID: [UUID]] = [:]
        for link in data.vendorChecklistLinks {
            let vendorID = BackupValues.uuid(for: link.vendorId)
            let checklistID = BackupValues.uuid(for: link.checklistId)
            guard vendorIDs.contains(vendorID), checklistIndex[checklistID] != nil else { throw RestoreProblem.damaged }
            vendorChecklists[vendorID, default: []].append(checklistID)
        }
        self.vendorChecklists = vendorChecklists

        // A colour that isn't one makes the backup damaged; all are kept,
        // even past the five the app lets the couple add.
        colours = try data.weddingColours.map { row in
            guard let argb = BackupValues.argb(fromHex: row.color) else { throw RestoreProblem.damaged }
            return Colour(id: row.id, colorARGB: argb, name: String(row.name.prefix(30)), position: row.position)
        }
        try Self.requireUnique(colours.map(\.id))
    }

    /// The names and wedding date, or `damaged` if the date can't be read.
    static func profile(from row: BackupProfile) throws -> UserProfile {
        var weddingDate: Date?
        if let text = row.weddingDate {
            guard let date = DayText.date(from: text) else { throw RestoreProblem.damaged }
            weddingDate = date
        }
        return UserProfile(partnerOneName: row.partnerOneName, partnerTwoName: row.partnerTwoName, weddingDate: weddingDate)
    }

    private static func requireUnique<Value: Hashable>(_ values: [Value]) throws {
        guard Set(values).count == values.count else { throw RestoreProblem.damaged }
    }
}
