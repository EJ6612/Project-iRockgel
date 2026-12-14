//
//  PlanSync.swift
//  Project iRockgel
//

import Foundation
import CryptoKit
import SwiftData

/// The plan's tables as group sync names them, the same as Android's
/// database tables. Parents come before children: rows are saved in this
/// order, and deleted in the reverse.
nonisolated enum SyncTable: String, CaseIterable, Sendable {
    case categories
    case vendors
    case checklists
    case checklistItems = "checklist_items"
    case checklistDates = "checklist_dates"
    case events
    case eventVendorLinks = "event_vendor_cross_ref"
    case eventChecklistLinks = "event_checklist_cross_ref"
    case vendorChecklistLinks = "vendor_checklist_cross_ref"
    case weddingColours = "wedding_colours"

    /// Joins the parts of a two-part key, e.g. "<checklist id>|2027-04-16".
    static let keySeparator = "|"

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }

    static func key(_ parts: String...) -> String {
        parts.joined(separator: keySeparator)
    }
}

/// When each item of the plan last changed, and on which device: the
/// iOS counterpart of Android's `sync_meta` table, which database triggers
/// keep there. SwiftData has no triggers, so the plan is compared with the
/// ledger instead: an item whose fields changed, appeared or went is this
/// device's change. Kept in a file in Application Support.
nonisolated struct SyncLedger: Codable, Equatable, Sendable {
    nonisolated struct Entry: Codable, Equatable, Sendable {
        /// When it changed, in milliseconds since 1970; always later than the
        /// previous value, even if the clock went back.
        var updatedAt: Int64
        /// The device that changed it (16 bytes, base64url).
        var deviceId: String
        var deleted: Bool
        /// This device's own running count of changes.
        var seq: Int64
        /// The item's fields when last seen, hashed; empty once deleted.
        var hash: String
    }

    /// By `id(table, key)`.
    var entries: [String: Entry] = [:]
    var lastSeq: Int64 = 0
    /// False until the plan was first read.
    var started = false

    static func id(_ table: SyncTable, _ key: String) -> String {
        table.rawValue + "\u{1F}" + key
    }

    static func parse(_ id: String) -> (table: SyncTable, key: String)? {
        guard let split = id.firstIndex(of: "\u{1F}"),
              let table = SyncTable(rawValue: String(id[..<split]))
        else { return nil }
        return (table, String(id[id.index(after: split)...]))
    }

    private static var fileURL: URL {
        URL.applicationSupportDirectory.appending(path: "sync-ledger.json")
    }

    static func load() -> SyncLedger {
        guard let data = try? Data(contentsOf: fileURL),
              let ledger = try? JSONDecoder().decode(SyncLedger.self, from: data)
        else { return SyncLedger() }
        return ledger
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self) else { return }
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? data.write(to: Self.fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    static func remove() {
        try? FileManager.default.removeItem(at: fileURL)
    }
}

/// One item of the plan, in the backup format (SRS R10.1), as group sync sends it.
nonisolated struct PlanRow: Sendable {
    let table: SyncTable
    let key: String
    let fields: [String: JSONValue]
    let hash: String

    var id: String { SyncLedger.id(table, key) }

    init<Row: Encodable>(_ table: SyncTable, _ key: String, _ row: Row) throws {
        self.table = table
        self.key = key
        guard case .object(let fields) = try JSONValue.from(row) else { throw GroupProtocolError.invalid("Not an object") }
        self.fields = fields
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(fields)
        hash = Data(SHA256.hash(data: bytes)).prefix(16).base64EncodedString()
    }

    /// Every item in `data`, by `id`.
    static func rows(of data: BackupData) -> [String: PlanRow] {
        var rows: [PlanRow] = []
        for row in data.categories { rows.appendIfAny(try? PlanRow(.categories, row.id, row)) }
        for row in data.vendors { rows.appendIfAny(try? PlanRow(.vendors, row.id, row)) }
        for row in data.checklists { rows.appendIfAny(try? PlanRow(.checklists, row.id, row)) }
        for row in data.checklistItems { rows.appendIfAny(try? PlanRow(.checklistItems, row.id, row)) }
        for row in data.checklistDates {
            rows.appendIfAny(try? PlanRow(.checklistDates, SyncTable.key(row.checklistId, row.date), row))
        }
        for row in data.events { rows.appendIfAny(try? PlanRow(.events, row.id, row)) }
        for row in data.eventVendorLinks {
            rows.appendIfAny(try? PlanRow(.eventVendorLinks, SyncTable.key(row.eventId, row.vendorId), row))
        }
        for row in data.eventChecklistLinks {
            rows.appendIfAny(try? PlanRow(.eventChecklistLinks, SyncTable.key(row.eventId, row.checklistId), row))
        }
        for row in data.vendorChecklistLinks {
            rows.appendIfAny(try? PlanRow(.vendorChecklistLinks, SyncTable.key(row.vendorId, row.checklistId), row))
        }
        for row in data.weddingColours { rows.appendIfAny(try? PlanRow(.weddingColours, row.id, row)) }
        return Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

nonisolated private extension Array where Element == PlanRow {
    mutating func appendIfAny(_ row: PlanRow?) {
        if let row { append(row) }
    }
}

extension StorageKeys {
    /// When the wedding date last changed, in milliseconds since 1970, so
    /// the most recent change wins in a wedding team (SRS R11.4e). The same
    /// key as on Android.
    static let weddingDateUpdatedAt = "wedding_date_updated_at"
    /// This device's id for sync (16 bytes, base64url).
    static let syncDeviceID = "sync_device_id"
}

/// The plan in SwiftData and the saved profile, as group sync sees it.
@MainActor
final class SwiftDataPlan: PlanData {
    private let context: ModelContext
    private let defaults: UserDefaults
    private var ledger: SyncLedger
    /// True while another device's changes are saved, so they aren't taken
    /// for this device's own.
    private(set) var isApplying = false

    init(context: ModelContext, defaults: UserDefaults = .standard) {
        self.context = context
        self.defaults = defaults
        ledger = SyncLedger.load()
        Self.migrateWeddingDateStamp(defaults: defaults)
    }

    /// This device's id, made the first time.
    static func deviceID(defaults: UserDefaults = .standard) -> String {
        if let saved = defaults.string(forKey: StorageKeys.syncDeviceID),
           (try? GroupCrypto.unb64(saved, length: idBytes)) != nil {
            return saved
        }
        let id = GroupCrypto.b64(GroupCrypto.randomBytes(idBytes))
        defaults.set(id, forKey: StorageKeys.syncDeviceID)
        return id
    }

    /// A wedding date saved before dates had a change time counts as the
    /// oldest change, so the team's date replaces it, and one typed later
    /// wins.
    private static func migrateWeddingDateStamp(defaults: UserDefaults) {
        guard defaults.object(forKey: StorageKeys.weddingDateUpdatedAt) == nil,
              DayText.date(from: defaults.string(forKey: StorageKeys.weddingDate) ?? "") != nil
        else { return }
        defaults.set(Int64(1), forKey: StorageKeys.weddingDateUpdatedAt)
    }

    func deviceID() -> String {
        Self.deviceID(defaults: defaults)
    }

    // MARK: Finding this device's changes

    private func currentRows() -> [String: PlanRow] {
        PlanRow.rows(of: BackupContents.collect(from: context, defaults: defaults))
    }

    /// Compares the plan with the ledger, and records what changed here as
    /// this device's changes. Call after the user's edits are saved.
    @discardableResult
    func scan() -> [String: PlanRow] {
        let rows = currentRows()
        guard !isApplying else { return rows }
        let me = deviceID()
        if !ledger.started {
            // What was there before sharing counts as the oldest version:
            // anything a team member changed later replaces it. It still
            // counts as this phone's, so joining a team adds it there, as on
            // Android; a new team's creator has it sent in the snapshot instead.
            for (id, row) in rows.sorted(by: { $0.key < $1.key }) {
                ledger.lastSeq += 1
                ledger.entries[id] = SyncLedger.Entry(
                    updatedAt: 0, deviceId: me, deleted: false, seq: ledger.lastSeq, hash: row.hash
                )
            }
            ledger.started = true
            ledger.save()
            return rows
        }
        let now = currentMillis()
        var changed = false
        for (id, row) in rows {
            if let entry = ledger.entries[id], !entry.deleted, entry.hash == row.hash { continue }
            stamp(id, deleted: false, hash: row.hash, now: now, me: me)
            changed = true
        }
        for (id, entry) in ledger.entries where !entry.deleted && rows[id] == nil {
            stamp(id, deleted: true, hash: "", now: now, me: me)
            changed = true
        }
        if changed { ledger.save() }
        return rows
    }

    private func stamp(_ id: String, deleted: Bool, hash: String, now: Int64, me: String) {
        let previous = ledger.entries[id]?.updatedAt ?? 0
        ledger.lastSeq += 1
        ledger.entries[id] = SyncLedger.Entry(
            updatedAt: max(now, previous + 1), deviceId: me, deleted: deleted, seq: ledger.lastSeq, hash: hash
        )
    }

    func localChanges(afterSeq: Int64) -> LocalChanges {
        let rows = scan()
        let me = deviceID()
        let entries = ledger.entries
            .filter { $0.value.seq > afterSeq && $0.value.deviceId == me }
            .sorted { $0.value.seq < $1.value.seq }
        let changes = entries.compactMap { item($0.key, $0.value, rows: rows) }
        return LocalChanges(changes: changes, weddingDate: weddingDate(), upToSeq: ledger.lastSeq)
    }

    func snapshot() -> LocalChanges {
        let rows = scan()
        let changes = ledger.entries
            .sorted { ($0.value.seq, $0.key) < ($1.value.seq, $1.key) }
            .compactMap { item($0.key, $0.value, rows: rows) }
        return LocalChanges(changes: changes, weddingDate: weddingDate(), upToSeq: ledger.lastSeq)
    }

    private func item(_ id: String, _ entry: SyncLedger.Entry, rows: [String: PlanRow]) -> ItemChange? {
        guard let (table, key) = SyncLedger.parse(id) else { return nil }
        // A row missing without a deletion recorded counts as deleted.
        let row = entry.deleted ? nil : rows[id]
        return ItemChange(
            op: row == nil ? ItemChange.delete : ItemChange.upsert,
            table: table.rawValue,
            key: key,
            stamp: Stamp(wallMillis: entry.updatedAt, counter: 0, deviceID: entry.deviceId),
            row: row?.fields
        )
    }

    /// Stamped with this device's id: a member sends only their own stamps,
    /// and the date it got from others was already marked sent.
    private func weddingDate() -> WeddingDateValue {
        let text = defaults.string(forKey: StorageKeys.weddingDate) ?? ""
        let updatedAt = (defaults.object(forKey: StorageKeys.weddingDateUpdatedAt) as? NSNumber)?.int64Value ?? 0
        return WeddingDateValue(
            date: DayText.date(from: text) == nil ? nil : text,
            stamp: Stamp(wallMillis: updatedAt, counter: 0, deviceID: deviceID())
        )
    }

    // MARK: Saving others' changes

    func apply(_ changes: [ItemChange], weddingDate: WeddingDateValue?) -> Int {
        // This device's own edits are recorded first, with their own times.
        scan()
        var applied = 0
        if !changes.isEmpty {
            applied = applyItems(changes)
        }
        if let weddingDate { applyWeddingDate(weddingDate) }
        return applied
    }

    private func applyItems(_ changes: [ItemChange]) -> Int {
        // Parents first when saving; children first when deleting.
        let ordered = changes
            .compactMap { change -> (SyncTable, ItemChange)? in
                guard let table = SyncTable(rawValue: change.table),
                      change.op == ItemChange.upsert || change.op == ItemChange.delete,
                      (try? GroupCrypto.unb64(change.stamp.deviceID, length: idBytes)) != nil
                else { return nil }
                return (table, change)
            }
            .sorted { lhs, rhs in
                func rank(_ entry: (SyncTable, ItemChange)) -> (Int, Int) {
                    let deleted = entry.1.deleted || entry.1.row == nil
                    return (deleted ? 1 : 0, deleted ? -entry.0.order : entry.0.order)
                }
                return rank(lhs) < rank(rhs)
            }

        isApplying = true
        defer { isApplying = false }
        let saved = ledger
        var writer = PlanWriter(context: context)
        var applied = 0
        for (table, change) in ordered {
            let id = SyncLedger.id(table, change.key)
            let theirs = Stamp(wallMillis: change.stamp.wallMillis, counter: 0, deviceID: change.stamp.deviceID)
            if let entry = ledger.entries[id] {
                let mine = Stamp(wallMillis: entry.updatedAt, counter: 0, deviceID: entry.deviceId)
                guard theirs > mine else { continue }
            }
            let deleted = change.deleted || change.row == nil
            let done: Bool
            if deleted {
                done = writer.delete(table, key: change.key)
            } else if let row = change.row {
                done = writer.write(table, row: row)
            } else {
                done = false
            }
            guard done else { continue } // e.g. its parent is gone
            ledger.lastSeq += 1
            ledger.entries[id] = SyncLedger.Entry(
                updatedAt: theirs.wallMillis, deviceId: theirs.deviceID, deleted: deleted, seq: ledger.lastSeq, hash: ""
            )
            applied += 1
        }
        guard applied > 0 else { return 0 }
        writer.moveEventsWithMissingCategoryToOther()
        do {
            try context.save()
        } catch {
            context.rollback()
            ledger = saved
            return 0
        }
        absorb()
        BackupContents.rescheduleAllReminders(in: context)
        return applied
    }

    /// Brings the ledger's fields up to date with the plan after saving
    /// others' changes, without counting anything as this device's change:
    /// what they deleted with them (a checklist's items) stays deleted, and
    /// what this device keeps differently (one date per checklist) isn't sent back.
    private func absorb() {
        let rows = currentRows()
        let me = deviceID()
        for (id, entry) in ledger.entries {
            var next = entry
            if let row = rows[id] {
                next.deleted = false
                next.hash = row.hash
            } else {
                next.deleted = true
                next.hash = ""
            }
            if next != entry { ledger.entries[id] = next }
        }
        for (id, row) in rows where ledger.entries[id] == nil {
            ledger.entries[id] = SyncLedger.Entry(updatedAt: 0, deviceId: me, deleted: false, seq: 0, hash: row.hash)
        }
        ledger.save()
    }

    /// A missing date, or one that can't be read, is ignored rather than
    /// clearing this phone's: the profile needs one (SRS R2.1).
    private func applyWeddingDate(_ value: WeddingDateValue) {
        guard let text = value.date, let date = DayText.date(from: text) else { return }
        let current = (defaults.object(forKey: StorageKeys.weddingDateUpdatedAt) as? NSNumber)?.int64Value ?? 0
        guard value.stamp.wallMillis > current else { return }
        defaults.set(value.stamp.wallMillis, forKey: StorageKeys.weddingDateUpdatedAt)
        defaults.set(DayText.text(from: date), forKey: StorageKeys.weddingDate)
    }

    // MARK: Names

    func myName() -> String {
        defaults.string(forKey: StorageKeys.partnerOneName) ?? ""
    }

    func setPartnerName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        defaults.set(trimmed, forKey: StorageKeys.partnerTwoName)
    }

    func fillMyName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, myName().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        defaults.set(trimmed, forKey: StorageKeys.partnerOneName)
    }

    /// Forgets every change time, e.g. once this device leaves its team:
    /// the next team starts from the plan as it is then.
    func reset() {
        ledger = SyncLedger()
        SyncLedger.remove()
    }
}

/// Saves single items into SwiftData, finding the ones already there by id.
@MainActor
private struct PlanWriter {
    let context: ModelContext
    private var categories: [String: EventCategory] = [:]
    private var vendors: [UUID: Vendor] = [:]
    private var checklists: [UUID: Checklist] = [:]
    private var items: [UUID: ChecklistItem] = [:]
    private var events: [UUID: Event] = [:]
    private var colours: [String: WeddingColour] = [:]

    init(context: ModelContext) {
        self.context = context
        for category in Self.all(EventCategory.self, in: context) { categories[category.id] = category }
        for vendor in Self.all(Vendor.self, in: context) { vendors[vendor.id] = vendor }
        for checklist in Self.all(Checklist.self, in: context) { checklists[checklist.id] = checklist }
        for item in Self.all(ChecklistItem.self, in: context) { items[item.id] = item }
        for event in Self.all(Event.self, in: context) { events[event.id] = event }
        for colour in Self.all(WeddingColour.self, in: context) { colours[colour.id] = colour }
    }

    private static func all<T: PersistentModel>(_ type: T.Type, in context: ModelContext) -> [T] {
        ((try? context.fetch(FetchDescriptor<T>())) ?? []).filter { !$0.isGone }
    }

    private func decode<T: Decodable>(_ type: T.Type, _ row: [String: JSONValue]) -> T? {
        try? JSONValue.object(row).decoded(as: type)
    }

    private func pair(_ key: String) -> (String, String)? {
        let parts = key.components(separatedBy: SyncTable.keySeparator)
        guard parts.count == 2 else { return nil }
        return (parts[0], parts[1])
    }

    // MARK: Saving

    /// - Returns: false if the row couldn't be saved, e.g. its checklist is gone.
    mutating func write(_ table: SyncTable, row: [String: JSONValue]) -> Bool {
        switch table {
        case .categories:
            guard let r = decode(BackupCategory.self, row) else { return false }
            let category = categories[r.id] ?? {
                let new = EventCategory(id: r.id, name: r.name, colorARGB: 0, emoji: r.emoji)
                context.insert(new)
                return new
            }()
            category.name = r.name
            category.colorARGB = BackupValues.argb(fromSigned: r.color)
            category.emoji = r.emoji
            categories[r.id] = category
        case .vendors:
            guard let r = decode(BackupVendor.self, row) else { return false }
            let id = BackupValues.uuid(for: r.id)
            let vendor = vendors[id] ?? {
                let new = Vendor(name: r.name)
                new.id = id
                context.insert(new)
                return new
            }()
            vendor.name = r.name
            vendor.emoji = r.emoji
            vendor.phone = r.phone
            vendor.isTextable = r.textable
            vendor.email = r.email
            vendor.address = r.address
            vendor.notes = r.notes
            vendors[id] = vendor
        case .checklists:
            guard let r = decode(BackupChecklist.self, row) else { return false }
            let id = BackupValues.uuid(for: r.id)
            let checklist = checklists[id] ?? {
                let new = Checklist(title: r.title)
                new.id = id
                context.insert(new)
                return new
            }()
            checklist.title = r.title
            checklists[id] = checklist
        case .checklistItems:
            guard let r = decode(BackupChecklistItem.self, row),
                  let checklist = checklists[BackupValues.uuid(for: r.checklistId)]
            else { return false }
            let id = BackupValues.uuid(for: r.id)
            let item = items[id] ?? {
                let new = ChecklistItem(title: r.title, position: r.position)
                new.id = id
                context.insert(new)
                return new
            }()
            item.title = r.title
            item.position = r.position
            item.isComplete = r.checked
            item.checklist = checklist
            items[id] = item
        case .checklistDates:
            // This app keeps one date per checklist: the latest saved.
            guard let r = decode(BackupChecklistDate.self, row),
                  let checklist = checklists[BackupValues.uuid(for: r.checklistId)],
                  let day = DayText.date(from: r.date)
            else { return false }
            var minutes: Int?
            if let time = r.time {
                guard let parsed = BackupValues.minutes(fromTime: time) else { return false }
                minutes = parsed
            }
            checklist.dueDayText = DayText.text(from: day)
            checklist.dueTimeMinutes = minutes
            checklist.remind = r.remind
        case .events:
            guard let r = decode(BackupEvent.self, row),
                  let start = LocalDateTimeText.date(from: r.start),
                  let end = LocalDateTimeText.date(from: r.end)
            else { return false }
            var custom: String?
            if let text = r.customReminderAt {
                guard let date = LocalDateTimeText.date(from: text) else { return false }
                custom = LocalDateTimeText.text(from: date)
            }
            let id = BackupValues.uuid(for: r.id)
            let event = events[id] ?? {
                let new = Event(title: r.title, start: start, end: end)
                new.id = id
                context.insert(new)
                return new
            }()
            event.title = r.title
            event.startText = LocalDateTimeText.text(from: start)
            event.endText = LocalDateTimeText.text(from: end)
            // A category this phone doesn't have means "Other".
            event.category = categories[r.categoryId] ?? categories[EventCategory.otherID]
            event.reminderMinutesBefore = custom == nil ? r.reminderMinutesBefore : nil
            event.customReminderText = custom
            event.location = r.location
            event.notes = r.notes
            events[id] = event
        case .eventVendorLinks:
            guard let r = decode(BackupEventVendorLink.self, row),
                  let event = events[BackupValues.uuid(for: r.eventId)],
                  let vendor = vendors[BackupValues.uuid(for: r.vendorId)]
            else { return false }
            if !event.vendors.contains(where: { $0.id == vendor.id }) { event.vendors.append(vendor) }
        case .eventChecklistLinks:
            guard let r = decode(BackupEventChecklistLink.self, row),
                  let event = events[BackupValues.uuid(for: r.eventId)],
                  let checklist = checklists[BackupValues.uuid(for: r.checklistId)]
            else { return false }
            if !event.checklists.contains(where: { $0.id == checklist.id }) { event.checklists.append(checklist) }
        case .vendorChecklistLinks:
            guard let r = decode(BackupVendorChecklistLink.self, row),
                  let vendor = vendors[BackupValues.uuid(for: r.vendorId)],
                  let checklist = checklists[BackupValues.uuid(for: r.checklistId)]
            else { return false }
            if !vendor.checklists.contains(where: { $0.id == checklist.id }) { vendor.checklists.append(checklist) }
        case .weddingColours:
            guard let r = decode(BackupWeddingColour.self, row),
                  let argb = BackupValues.argb(fromHex: r.color)
            else { return false }
            let colour = colours[r.id] ?? {
                let new = WeddingColour(id: r.id, colorARGB: argb, name: "", position: r.position)
                context.insert(new)
                return new
            }()
            colour.colorARGB = argb
            colour.name = String(r.name.prefix(30))
            colour.position = r.position
            colours[r.id] = colour
        }
        return true
    }

    // MARK: Deleting

    mutating func delete(_ table: SyncTable, key: String) -> Bool {
        switch table {
        case .categories:
            // The built-in "Other" category is never deleted (SRS R5.4).
            if key != EventCategory.otherID, let category = categories.removeValue(forKey: key) {
                context.delete(category)
            }
        case .vendors:
            if let vendor = vendors.removeValue(forKey: BackupValues.uuid(for: key)) { context.delete(vendor) }
        case .checklists:
            if let checklist = checklists.removeValue(forKey: BackupValues.uuid(for: key)) {
                for item in checklist.items { items.removeValue(forKey: item.id) }
                context.delete(checklist) // and its items
            }
        case .checklistItems:
            if let item = items.removeValue(forKey: BackupValues.uuid(for: key)) { context.delete(item) }
        case .events:
            if let event = events.removeValue(forKey: BackupValues.uuid(for: key)) { context.delete(event) }
        case .checklistDates:
            guard let (checklistID, date) = pair(key) else { return false }
            if let checklist = checklists[BackupValues.uuid(for: checklistID)], checklist.dueDayText == date {
                checklist.dueDayText = nil
                checklist.dueTimeMinutes = nil
                checklist.remind = false
            }
        case .eventVendorLinks:
            guard let (eventID, vendorID) = pair(key) else { return false }
            let vendor = BackupValues.uuid(for: vendorID)
            events[BackupValues.uuid(for: eventID)]?.vendors.removeAll { $0.id == vendor }
        case .eventChecklistLinks:
            guard let (eventID, checklistID) = pair(key) else { return false }
            let checklist = BackupValues.uuid(for: checklistID)
            events[BackupValues.uuid(for: eventID)]?.checklists.removeAll { $0.id == checklist }
        case .vendorChecklistLinks:
            guard let (vendorID, checklistID) = pair(key) else { return false }
            let checklist = BackupValues.uuid(for: checklistID)
            vendors[BackupValues.uuid(for: vendorID)]?.checklists.removeAll { $0.id == checklist }
        case .weddingColours:
            if let colour = colours.removeValue(forKey: key) { context.delete(colour) }
        }
        return true
    }

    /// After another device deleted a category: its events move to "Other" (SRS R5.4).
    mutating func moveEventsWithMissingCategoryToOther() {
        if categories[EventCategory.otherID] == nil {
            let other = EventCategory(style: .otherDefault)
            context.insert(other)
            categories[EventCategory.otherID] = other
        }
        let other = categories[EventCategory.otherID]
        for event in events.values {
            if let category = event.category, !category.isGone, categories[category.id] != nil { continue }
            event.category = other
        }
    }
}
