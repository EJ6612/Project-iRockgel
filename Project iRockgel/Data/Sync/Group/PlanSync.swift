//
//  PlanSync.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// The plan's tables as team sync names them, parents first
/// (docs/sync-protocol.md, "Items"). Rows use the backup format.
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

    /// Joins the columns of a two-column key.
    static let keySeparator = "|"

    var order: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// This phone's changes, or its whole plan, ready to send.
struct LocalChanges {
    var changes: [ItemChange]
    var weddingDate: WeddingDateValue?
    /// This phone's change number when they were collected.
    var upToSeq: Int64
}

/// The plan as team sync sees it (SRS R11.4e): every item's latest change,
/// stamped by the device that made it, and applying other members' changes
/// where they're newer.
///
/// Android records changes with database triggers. Here the plan is
/// compared with what was last recorded, row by row in the backup format,
/// each time it's saved and before each sync: a row that changed gets a new
/// stamp from this phone, a row that's gone a deletion ("tombstone"), kept
/// for 12 months.
final class PlanSync {
    static let shared = PlanSync(container: AppModelContainer.shared, defaults: .standard)

    /// One row's latest change.
    struct RowMeta: Codable, Equatable {
        var table: String
        var key: String
        var stamp: Stamp
        /// The row's JSON as last seen here, to notice changes; "" if deleted.
        var hash: String
        var deleted: Bool
        /// This phone's change number when it was recorded.
        var seq: Int64
    }

    private struct Saved: Codable {
        var seq: Int64 = 0
        var clock: Int64 = 0
        var rows: [String: RowMeta] = [:]
        /// The wedding date as last seen, and when it last changed.
        var dateText: String?
        var dateUpdatedAt: Int64 = 0
    }

    /// Deletions are remembered this long (docs/sync-protocol.md).
    static let tombstoneMillis: Int64 = 365 * 24 * 3_600_000

    let container: ModelContainer
    let defaults: UserDefaults
    private let file: URL?
    private var saved = Saved()
    /// False when there was no record to load: a new install, or one whose
    /// app was deleted, which keeps its team in the Keychain.
    private(set) var hadRecord = false
    var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }

    /// - Parameter file: where the records are kept; nil keeps them in memory (tests).
    init(container: ModelContainer, defaults: UserDefaults, file: URL? = PlanSync.defaultFile) {
        self.container = container
        self.defaults = defaults
        self.file = file
        if let file, let data = try? Data(contentsOf: file),
           let loaded = try? JSONDecoder().decode(Saved.self, from: data) {
            saved = loaded
            hadRecord = true
        }
    }

    static var defaultFile: URL? {
        guard let folder = try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                        appropriateFor: nil, create: true)
        else { return nil }
        return folder.appending(path: "plan-sync.json")
    }

    private var context: ModelContext { container.mainContext }

    /// This phone's id, which stamps its changes (16 bytes, base64url).
    var deviceID: String { DeviceIdentity.id(defaults) }

    var latestSeq: Int64 { saved.seq }

    // MARK: Recording this phone's changes

    /// Records what changed on this phone since last time. Cheap enough to
    /// run after every save.
    @discardableResult
    func scan() -> Bool {
        guard let rows = try? currentRows() else { return false }
        let me = deviceID
        var changed = false
        for (id, row) in rows {
            let meta = saved.rows[id]
            if meta == nil || meta!.deleted || meta!.hash != row.hash {
                saved.seq += 1
                saved.rows[id] = RowMeta(table: row.table.rawValue, key: row.key,
                                         stamp: Stamp(tick(after: meta?.stamp), 0, me),
                                         hash: row.hash, deleted: false, seq: saved.seq)
                changed = true
            }
        }
        for (id, meta) in saved.rows where !meta.deleted && rows[id] == nil {
            saved.seq += 1
            saved.rows[id] = RowMeta(table: meta.table, key: meta.key, stamp: Stamp(tick(after: meta.stamp), 0, me),
                                     hash: "", deleted: true, seq: saved.seq)
            changed = true
        }
        // Old deletions are forgotten.
        let oldest = now() - Self.tombstoneMillis
        let old = saved.rows.filter { $0.value.deleted && $0.value.stamp.wallMillis < oldest }.map(\.key)
        for id in old { saved.rows[id] = nil }
        changed = changed || !old.isEmpty

        let date = weddingDateText
        if date != saved.dateText {
            saved.dateText = date
            if date != nil { saved.dateUpdatedAt = max(tick(), saved.dateUpdatedAt + 1) }
            changed = true
        }
        if changed { save() }
        return changed
    }

    /// Joining a team: the team's wedding date wins over this phone's
    /// (SRS R11.4e), so this phone's counts as older than any.
    func prepareForJoining() {
        scan()
        saved.dateUpdatedAt = 0
        save()
    }

    /// This phone's own changes recorded after change number `afterSeq`.
    func localChanges(afterSeq: Int64) -> LocalChanges {
        scan()
        let me = deviceID
        return collect(saved.rows.values.filter { $0.seq > afterSeq && $0.stamp.deviceId == me })
    }

    /// Every item and deletion still remembered: the team cloud's content.
    func snapshot() -> LocalChanges {
        scan()
        return collect(Array(saved.rows.values))
    }

    private func collect(_ metas: [RowMeta]) -> LocalChanges {
        let rows = (try? currentRows()) ?? [:]
        let changes = metas.sorted { ($0.seq, $0.table, $0.key) < ($1.seq, $1.table, $1.key) }.map { meta in
            let row = meta.deleted ? nil : rows[Self.id(meta.table, meta.key)]?.row
            return ItemChange(op: row == nil ? ItemChange.delete : ItemChange.upsert, table: meta.table,
                              key: meta.key, stamp: meta.stamp, row: row)
        }
        let date = saved.dateText.map {
            WeddingDateValue(date: $0, stamp: Stamp(saved.dateUpdatedAt, 0, deviceID))
        }
        return LocalChanges(changes: changes, weddingDate: date, upToSeq: saved.seq)
    }

    // MARK: Applying the team's changes

    /// Saves the changes that are newer than this phone's version, in one
    /// save. A row that can't be saved, such as a checklist item whose
    /// checklist was deleted here, is skipped.
    ///
    /// - Returns: how many items changed here.
    @discardableResult
    func apply(_ changes: [ItemChange], weddingDate: WeddingDateValue?) -> Int {
        scan() // so this phone's own edits are stamped before comparing
        let ordered = changes
            .compactMap { change in SyncTable(rawValue: change.table).map { ($0, change) } }
            .sorted { a, b in
                if a.1.isDelete != b.1.isDelete { return !a.1.isDelete }
                return a.1.isDelete ? a.0.order > b.0.order : a.0.order < b.0.order
            }
        var applied = 0
        var touchedEvents = Set<UUID>()
        var touchedChecklists = Set<UUID>()
        var goneEvents = Set<UUID>()
        var goneChecklists = Set<UUID>()
        var models = Models(context: context)
        // Recorded only once the save works: a stamp kept for a change that
        // wasn't saved would make the old row look like this phone's edit.
        var recorded: [String: RowMeta] = [:]
        for (table, change) in ordered {
            let id = Self.id(change.table, change.key)
            if let local = recorded[id] ?? saved.rows[id], !(change.stamp > local.stamp) { continue }
            let ok: Bool
            if change.isDelete {
                ok = delete(table, key: change.key, models: &models, goneEvents: &goneEvents,
                            goneChecklists: &goneChecklists)
            } else if let row = change.row {
                ok = upsert(table, key: change.key, row: row, models: &models, events: &touchedEvents,
                            checklists: &touchedChecklists)
            } else {
                ok = false
            }
            if ok {
                recorded[id] = RowMeta(table: change.table, key: change.key, stamp: change.stamp, hash: "",
                                       deleted: change.isDelete, seq: saved.rows[id]?.seq ?? 0)
                applied += 1
            }
        }
        if applied > 0 {
            do {
                try context.save()
            } catch {
                context.rollback()
                return 0
            }
            saved.rows.merge(recorded) { _, new in new }
            absorb()
        }

        if let weddingDate, let date = weddingDate.date, LocalText.isDay(date),
           weddingDate.stamp.wallMillis > saved.dateUpdatedAt {
            defaults.set(date, forKey: StorageKeys.weddingDate)
            saved.dateText = date
            saved.dateUpdatedAt = weddingDate.stamp.wallMillis
            save()
        }

        // Reminders follow the plan (SRS R9).
        for id in goneEvents { EventReminders.cancel(for: id) }
        for id in goneChecklists { ChecklistReminders.cancel(for: id) }
        for event in models.events.values where touchedEvents.contains(event.id) && !event.isGone {
            EventReminders.update(for: event)
        }
        for checklist in models.checklists.values where touchedChecklists.contains(checklist.id) && !checklist.isGone {
            ChecklistReminders.update(for: checklist)
        }
        return applied
    }

    /// After applying: what the plan now holds becomes what was last seen,
    /// with no new stamps, so changes that followed from the team's (links
    /// that went with a deleted vendor, events moved to Other) aren't sent
    /// back as this phone's.
    private func absorb() {
        guard let rows = try? currentRows() else { return }
        for (id, row) in rows {
            if var meta = saved.rows[id] {
                meta.hash = row.hash
                meta.deleted = false
                saved.rows[id] = meta
            } else {
                // e.g. "Other", made again: in the snapshot, older than any change.
                saved.rows[id] = RowMeta(table: row.table.rawValue, key: row.key, stamp: Stamp(0, 0, deviceID),
                                         hash: row.hash, deleted: false, seq: 0)
            }
        }
        for (id, meta) in saved.rows where !meta.deleted && rows[id] == nil {
            saved.rows[id]?.deleted = true
            saved.rows[id]?.hash = ""
        }
        saved.dateText = weddingDateText ?? saved.dateText
        save()
    }

    // MARK: Names (SRS R11.5)

    var myName: String { defaults.string(forKey: StorageKeys.partnerOneName) ?? "" }

    func setPartnerName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { defaults.set(trimmed, forKey: StorageKeys.partnerTwoName) }
    }

    func fillMyName(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, myName.trimmingCharacters(in: .whitespaces).isEmpty {
            defaults.set(trimmed, forKey: StorageKeys.partnerOneName)
        }
    }

    // MARK: Rows

    private struct Row {
        let table: SyncTable
        let key: String
        let row: [String: JSONValue]
        let hash: String
    }

    private static func id(_ table: String, _ key: String) -> String { "\(table)\n\(key)" }

    var weddingDateText: String? {
        guard let text = defaults.string(forKey: StorageKeys.weddingDate), LocalText.isDay(text) else { return nil }
        return text
    }

    /// Every row of the plan as it is now, in the backup format.
    private func currentRows() throws -> [String: Row] {
        let data = try BackupStore.collect(from: context, defaults: defaults)
        var rows: [String: Row] = [:]
        func add<T: Encodable>(_ table: SyncTable, _ key: String, _ value: T) throws {
            let json = try JSONEncoder.sorted.encode(value)
            let row = try JSONDecoder().decode([String: JSONValue].self, from: json)
            rows[Self.id(table.rawValue, key)] = Row(table: table, key: key, row: row,
                                                     hash: String(decoding: json, as: UTF8.self))
        }
        let sep = SyncTable.keySeparator
        for row in data.categories { try add(.categories, row.id, row) }
        for row in data.vendors { try add(.vendors, row.id, row) }
        for row in data.checklists { try add(.checklists, row.id, row) }
        for row in data.checklistItems { try add(.checklistItems, row.id, row) }
        for row in data.checklistDates { try add(.checklistDates, row.checklistId + sep + row.date, row) }
        for row in data.events { try add(.events, row.id, row) }
        for row in data.eventVendorLinks { try add(.eventVendorLinks, row.eventId + sep + row.vendorId, row) }
        for row in data.eventChecklistLinks {
            try add(.eventChecklistLinks, row.eventId + sep + row.checklistId, row)
        }
        for row in data.vendorChecklistLinks {
            try add(.vendorChecklistLinks, row.vendorId + sep + row.checklistId, row)
        }
        for row in data.weddingColours { try add(.weddingColours, row.id, row) }
        return rows
    }

    /// The plan's models by id, fetched once per apply.
    private struct Models {
        var categories: [String: EventCategory] = [:]
        var events: [UUID: Event] = [:]
        var vendors: [UUID: Vendor] = [:]
        var checklists: [UUID: Checklist] = [:]
        var items: [UUID: ChecklistItem] = [:]

        init(context: ModelContext) {
            for model in (try? context.fetch(FetchDescriptor<EventCategory>())) ?? [] where !model.isGone {
                categories[model.id] = model
            }
            for model in (try? context.fetch(FetchDescriptor<Event>())) ?? [] where !model.isGone {
                events[model.id] = model
            }
            for model in (try? context.fetch(FetchDescriptor<Vendor>())) ?? [] where !model.isGone {
                vendors[model.id] = model
            }
            for model in (try? context.fetch(FetchDescriptor<Checklist>())) ?? [] where !model.isGone {
                checklists[model.id] = model
            }
            for model in (try? context.fetch(FetchDescriptor<ChecklistItem>())) ?? [] where !model.isGone {
                items[model.id] = model
            }
        }
    }

    private func pair(_ key: String) -> (String, String)? {
        let parts = key.components(separatedBy: SyncTable.keySeparator)
        return parts.count == 2 ? (parts[0], parts[1]) : nil
    }

    private func upsert(_ table: SyncTable, key: String, row: [String: JSONValue], models: inout Models,
                        events: inout Set<UUID>, checklists: inout Set<UUID>) -> Bool {
        let value = JSONValue.object(row)
        switch table {
        case .categories:
            guard let r = try? GroupJSON.convert(value, to: BackupCategory.self), r.id == key else { return false }
            let model = models.categories[r.id] ?? {
                let new = EventCategory(id: r.id, name: r.name, colorARGB: 0, emoji: r.emoji)
                context.insert(new)
                models.categories[r.id] = new
                return new
            }()
            model.name = r.name
            model.colorARGB = Int(UInt32(bitPattern: r.color))
            model.emoji = r.emoji
            return true

        case .vendors:
            guard let r = try? GroupJSON.convert(value, to: BackupVendor.self) else { return false }
            let id = BackupID.uuid(from: r.id)
            let model = models.vendors[id] ?? {
                let new = Vendor(name: r.name)
                new.id = id
                context.insert(new)
                models.vendors[id] = new
                return new
            }()
            model.name = r.name
            model.emoji = r.emoji
            model.phone = r.phone
            model.isTextable = r.textable
            model.email = r.email
            model.address = r.address
            model.notes = r.notes
            return true

        case .checklists:
            guard let r = try? GroupJSON.convert(value, to: BackupChecklist.self) else { return false }
            let id = BackupID.uuid(from: r.id)
            let model = models.checklists[id] ?? {
                let new = Checklist(title: r.title)
                new.id = id
                context.insert(new)
                models.checklists[id] = new
                return new
            }()
            model.title = r.title
            checklists.insert(id)
            return true

        case .checklistItems:
            guard let r = try? GroupJSON.convert(value, to: BackupChecklistItem.self),
                  let checklist = models.checklists[BackupID.uuid(from: r.checklistId)]
            else { return false }
            let id = BackupID.uuid(from: r.id)
            let model = models.items[id] ?? {
                let new = ChecklistItem(title: r.title, position: r.position)
                new.id = id
                context.insert(new)
                models.items[id] = new
                return new
            }()
            model.title = r.title
            model.isComplete = r.checked
            model.position = r.position
            if model.checklist !== checklist { model.checklist = checklist }
            return true

        case .checklistDates:
            guard let r = try? GroupJSON.convert(value, to: BackupChecklistDate.self), LocalText.isDay(r.date),
                  let checklist = models.checklists[BackupID.uuid(from: r.checklistId)]
            else { return false }
            var minutes: Int?
            if let time = r.time {
                guard let parsed = LocalText.minutes(fromTime: time) else { return false }
                minutes = parsed
            }
            checklist.dueDayText = r.date
            checklist.dueTimeMinutes = minutes
            checklist.remind = r.remind
            checklists.insert(checklist.id)
            return true

        case .events:
            guard let r = try? GroupJSON.convert(value, to: BackupEvent.self),
                  let start = LocalText.minuteDateTime(r.start), let end = LocalText.minuteDateTime(r.end)
            else { return false }
            var custom: String?
            if let text = r.customReminderAt {
                guard let parsed = LocalText.minuteDateTime(text) else { return false }
                custom = parsed
            }
            let id = BackupID.uuid(from: r.id)
            let model = models.events[id] ?? {
                let new = Event(title: r.title, start: Date(), end: Date())
                new.id = id
                context.insert(new)
                models.events[id] = new
                return new
            }()
            model.title = r.title
            model.startText = start
            model.endText = end
            model.reminderMinutesBefore = r.reminderMinutesBefore
            model.customReminderText = custom
            model.location = r.location
            model.notes = r.notes
            // An event whose category is missing moves to "Other".
            let category = models.categories[r.categoryId] ?? models.categories[EventCategory.otherID]
            if model.category !== category { model.category = category }
            events.insert(id)
            return true

        case .eventVendorLinks:
            guard let (a, b) = pair(key), let event = models.events[BackupID.uuid(from: a)],
                  let vendor = models.vendors[BackupID.uuid(from: b)]
            else { return false }
            if !event.vendors.contains(where: { $0.id == vendor.id }) { event.vendors.append(vendor) }
            return true

        case .eventChecklistLinks:
            guard let (a, b) = pair(key), let event = models.events[BackupID.uuid(from: a)],
                  let checklist = models.checklists[BackupID.uuid(from: b)]
            else { return false }
            if !event.checklists.contains(where: { $0.id == checklist.id }) { event.checklists.append(checklist) }
            return true

        case .vendorChecklistLinks:
            guard let (a, b) = pair(key), let vendor = models.vendors[BackupID.uuid(from: a)],
                  let checklist = models.checklists[BackupID.uuid(from: b)]
            else { return false }
            if !checklist.vendors.contains(where: { $0.id == vendor.id }) { checklist.vendors.append(vendor) }
            return true

        case .weddingColours:
            guard let r = try? GroupJSON.convert(value, to: BackupWeddingColour.self), r.isValidColour,
                  r.id == key
            else { return false }
            var colours = savedWeddingColours
            colours.removeAll { $0.id == r.id }
            colours.append(r)
            savedWeddingColours = colours
            return true
        }
    }

    private func delete(_ table: SyncTable, key: String, models: inout Models, goneEvents: inout Set<UUID>,
                        goneChecklists: inout Set<UUID>) -> Bool {
        switch table {
        case .categories:
            // "Other" is never deleted; its events then show as "Other".
            if key != EventCategory.otherID, let model = models.categories.removeValue(forKey: key) {
                context.delete(model)
            }
        case .vendors:
            if let model = models.vendors.removeValue(forKey: BackupID.uuid(from: key)) { context.delete(model) }
        case .checklists:
            let id = BackupID.uuid(from: key)
            if let model = models.checklists.removeValue(forKey: id) {
                for item in model.items { models.items[item.id] = nil }
                context.delete(model)
                goneChecklists.insert(id)
            }
        case .checklistItems:
            if let model = models.items.removeValue(forKey: BackupID.uuid(from: key)) { context.delete(model) }
        case .checklistDates:
            guard let (a, date) = pair(key) else { return false }
            if let checklist = models.checklists[BackupID.uuid(from: a)], checklist.dueDayText == date {
                checklist.dueDayText = nil
                checklist.dueTimeMinutes = nil
                checklist.remind = false
                goneChecklists.insert(checklist.id)
            }
        case .events:
            let id = BackupID.uuid(from: key)
            if let model = models.events.removeValue(forKey: id) {
                context.delete(model)
                goneEvents.insert(id)
            }
        case .eventVendorLinks:
            guard let (a, b) = pair(key) else { return false }
            if let event = models.events[BackupID.uuid(from: a)] {
                event.vendors.removeAll { $0.id == BackupID.uuid(from: b) }
            }
        case .eventChecklistLinks:
            guard let (a, b) = pair(key) else { return false }
            if let event = models.events[BackupID.uuid(from: a)] {
                event.checklists.removeAll { $0.id == BackupID.uuid(from: b) }
            }
        case .vendorChecklistLinks:
            guard let (a, b) = pair(key) else { return false }
            if let checklist = models.checklists[BackupID.uuid(from: b)] {
                checklist.vendors.removeAll { $0.id == BackupID.uuid(from: a) }
            }
        case .weddingColours:
            var colours = savedWeddingColours
            colours.removeAll { $0.id == key }
            savedWeddingColours = colours
        }
        return true
    }

    private var savedWeddingColours: [BackupWeddingColour] {
        get {
            guard let data = defaults.data(forKey: BackupKeys.weddingColours) else { return [] }
            return (try? JSONDecoder().decode([BackupWeddingColour].self, from: data)) ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: BackupKeys.weddingColours) }
        }
    }

    // MARK: Saving

    /// A hybrid clock: never earlier than the last stamp this phone made,
    /// and always later than the version being replaced, so an edit wins
    /// over the change it edits even if another phone's clock is ahead.
    private func tick(after previous: Stamp? = nil) -> Int64 {
        saved.clock = max(now(), saved.clock + 1, (previous?.wallMillis ?? 0) + 1)
        return saved.clock
    }

    private func save() {
        guard let file, let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// Forgets every record, e.g. in tests.
    func reset() {
        saved = Saved()
        save()
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }
}
