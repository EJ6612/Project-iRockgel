//
//  BackupStore.swift
//  Project iRockgel
//

import Foundation
import Security
import SwiftData

/// The names under which backup settings are saved in `UserDefaults`.
enum BackupKeys {
    /// Bool: encrypt backups with the recovery code (SRS R10.5). On unless
    /// the user turned it off.
    static let encrypt = "backup_encrypt"
    /// `AutoBackupFrequency` raw value (SRS R10.6b).
    static let autoFrequency = "auto_backup_frequency"
    /// Bookmark data for the folder chosen for automatic backups (SRS R10.6a).
    static let autoFolderBookmark = "auto_backup_folder"
    /// The folder's name, to show without resolving the bookmark.
    static let autoFolderName = "auto_backup_folder_name"
    /// Seconds since 1970 of the last automatic backup that worked.
    static let lastAutoBackupAt = "last_auto_backup_at"
    /// Bool: the last automatic backup failed.
    static let lastAutoBackupFailed = "last_auto_backup_failed"
    /// The wedding colours (SRS S6) of the last restored backup, as JSON,
    /// written back into each backup so they aren't lost (SRS R10.8). This
    /// app doesn't show them yet.
    static let weddingColours = "wedding_colours_json"
    /// The accent colour's ID from the last restored backup (SRS S6.2).
    static let accentColourID = "accent_colour_id"
}

/// How often automatic backups are made (SRS R10.6b). The raw values match
/// the Android app's.
enum AutoBackupFrequency: String, CaseIterable, Identifiable {
    case off = "Off"
    case daily = "Daily"
    case weekly = "Weekly"

    var id: Self { self }

    /// Days between backups, or nil when off.
    var days: Int? {
        switch self {
        case .off: nil
        case .daily: 1
        case .weekly: 7
        }
    }
}

/// This phone's recovery code (SRS R10.5a), kept in the keychain so
/// automatic backups can be encrypted without asking. It never leaves the
/// phone, apart from being shown to the user.
enum RecoveryCodeStore {
    private static let service = "dev.ej6612.rockgel.backup"
    private static let account = "recovery-code"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// The saved code, or nil if there is none yet.
    static func read() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let code = String(data: data, encoding: .utf8),
              BackupCrypto.isValid(code)
        else { return nil }
        return code
    }

    /// Saves `code` as this phone's code, replacing any other (SRS R10.5c).
    @discardableResult
    static func save(_ code: String) -> Bool {
        SecItemDelete(baseQuery as CFDictionary)
        var item = baseQuery
        item[kSecValueData as String] = Data(BackupCrypto.normalize(code).utf8)
        // Readable by automatic backups once the phone has been unlocked,
        // and never copied to another device.
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    /// The saved code, made the first time it is needed.
    static func getOrCreate() -> String {
        if let code = read() { return code }
        let code = BackupCrypto.generateRecoveryCode()
        save(code)
        return code
    }
}

/// Makes and restores backups (SRS R10): gathers everything in the app
/// into a backup file, and puts a backup's contents back.
///
/// Files only go where the user sends them: a file they save, or the folder
/// they chose for automatic backups.
@MainActor
enum BackupStore {
    /// True unless the user turned encryption off (SRS R10.5b).
    static func encrypts(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: BackupKeys.encrypt) as? Bool ?? true
    }

    /// A backup file of everything, encrypted unless the user turned that off.
    static func makeBackup(from context: ModelContext, defaults: UserDefaults = .standard) throws -> Data {
        try BackupArchive.write(
            collect(from: context, defaults: defaults),
            appVersion: AppInfo.version,
            recoveryCode: encrypts(defaults) ? RecoveryCodeStore.getOrCreate() : nil
        )
    }

    /// The name the save dialog suggests, e.g. "rockgel-backup-2026-12-06.zip".
    static func suggestedFileName(today: Date = Date()) -> String {
        "rockgel-backup-\(DayText.text(from: today)).zip"
    }

    /// Everything in the app, ready to write (SRS R10.1).
    static func collect(from context: ModelContext, defaults: UserDefaults = .standard) throws -> BackupData {
        let categories = try context.fetch(FetchDescriptor<EventCategory>())
        let events = try context.fetch(FetchDescriptor<Event>()).filter { !$0.isGone }
        let vendors = try context.fetch(FetchDescriptor<Vendor>()).filter { !$0.isGone }
        let checklists = try context.fetch(FetchDescriptor<Checklist>()).filter { !$0.isGone }

        var data = BackupData()
        let profile = UserProfile.loadSaved(from: defaults)
        data.profile = BackupProfile(
            yourName: profile.partnerOneName,
            partnerName: profile.partnerTwoName,
            weddingDate: profile.weddingDate.map(DayText.text(from:))
        )
        data.settings = BackupSettings(
            theme: defaults.string(forKey: StorageKeys.themeMode) ?? ThemeMode.system.rawValue,
            accentColourId: defaults.string(forKey: BackupKeys.accentColourID)
        )

        data.categories = categories.filter { !$0.isGone }.map {
            BackupCategory(id: $0.id, name: $0.name, color: Int32(truncatingIfNeeded: $0.colorARGB), emoji: $0.emoji)
        }
        data.events = events.map { event in
            BackupEvent(
                id: BackupID.text(event.id),
                title: event.title,
                start: event.startText,
                end: event.endText,
                categoryId: event.categoryID,
                reminderMinutesBefore: event.reminderMinutesBefore,
                customReminderAt: event.customReminderText,
                location: event.location,
                notes: event.notes
            )
        }
        data.vendors = vendors.map { vendor in
            BackupVendor(
                id: BackupID.text(vendor.id), name: vendor.name, emoji: vendor.emoji, phone: vendor.phone,
                textable: vendor.isTextable, email: vendor.email, address: vendor.address, notes: vendor.notes
            )
        }
        data.checklists = checklists.map { BackupChecklist(id: BackupID.text($0.id), title: $0.title) }
        for checklist in checklists {
            let checklistID = BackupID.text(checklist.id)
            data.checklistItems += checklist.sortedItems.filter { !$0.isGone }.map { item in
                BackupChecklistItem(
                    id: BackupID.text(item.id), checklistId: checklistID, title: item.title,
                    checked: item.isComplete, position: item.position
                )
            }
            if let day = checklist.dueDayText, LocalText.isDay(day) {
                data.checklistDates.append(BackupChecklistDate(
                    checklistId: checklistID,
                    date: day,
                    time: checklist.dueTimeMinutes.map(LocalText.time(fromMinutes:)),
                    remind: checklist.remind
                ))
            }
            data.vendorChecklistLinks += checklist.vendors.filter { !$0.isGone }.map {
                BackupVendorChecklistLink(vendorId: BackupID.text($0.id), checklistId: checklistID)
            }
        }
        for event in events {
            let eventID = BackupID.text(event.id)
            data.eventVendorLinks += event.vendors.filter { !$0.isGone }.map {
                BackupEventVendorLink(eventId: eventID, vendorId: BackupID.text($0.id))
            }
            data.eventChecklistLinks += event.checklists.filter { !$0.isGone }.map {
                BackupEventChecklistLink(eventId: eventID, checklistId: BackupID.text($0.id))
            }
        }
        data.weddingColours = savedWeddingColours(defaults)
            .sorted { ($0.position, $0.id) < ($1.position, $1.id) }
        return data
    }

    /// Replaces everything in the app with `contents` (SRS R10.2), in one
    /// save. If the save fails, everything is put back as it was.
    ///
    /// - Parameter restoreProfile: also restore the names and wedding date.
    ///   Off during setup, which shows them in the form to confirm instead.
    /// - Throws: `RestoreProblem.damaged` if the data couldn't be saved.
    static func restore(
        _ contents: BackupContents,
        restoreProfile: Bool,
        in context: ModelContext,
        defaults: UserDefaults = .standard
    ) throws {
        let oldEvents = try context.fetch(FetchDescriptor<Event>())
        let oldChecklists = try context.fetch(FetchDescriptor<Checklist>())
        let oldEventIDs = oldEvents.map(\.id)
        let oldChecklistIDs = oldChecklists.map(\.id)

        let autosave = context.autosaveEnabled
        context.autosaveEnabled = false
        defer { context.autosaveEnabled = autosave }

        var newEvents: [Event] = []
        var newChecklists: [Checklist] = []
        do {
            for item in try context.fetch(FetchDescriptor<ChecklistItem>()) { context.delete(item) }
            for checklist in oldChecklists { context.delete(checklist) }
            for event in oldEvents { context.delete(event) }
            for vendor in try context.fetch(FetchDescriptor<Vendor>()) { context.delete(vendor) }
            for category in try context.fetch(FetchDescriptor<EventCategory>()) { context.delete(category) }

            var categories: [String: EventCategory] = [:]
            for category in contents.categories {
                let model = EventCategory(id: category.id, name: category.name,
                                          colorARGB: category.colorARGB, emoji: category.emoji)
                context.insert(model)
                categories[category.id] = model
            }

            var checklists: [UUID: Checklist] = [:]
            for checklist in contents.checklists {
                let model = Checklist(title: checklist.title)
                model.id = checklist.id
                model.dueDayText = checklist.dueDayText
                model.dueTimeMinutes = checklist.dueTimeMinutes
                model.remind = checklist.remind
                context.insert(model)
                for item in checklist.items {
                    let itemModel = ChecklistItem(title: item.title, position: item.position)
                    itemModel.id = item.id
                    itemModel.isComplete = item.isComplete
                    context.insert(itemModel)
                    itemModel.checklist = model
                }
                checklists[checklist.id] = model
                newChecklists.append(model)
            }

            var vendors: [UUID: Vendor] = [:]
            for vendor in contents.vendors {
                let model = Vendor(name: vendor.name)
                model.id = vendor.id
                model.emoji = vendor.emoji
                model.phone = vendor.phone
                model.isTextable = vendor.isTextable
                model.email = vendor.email
                model.address = vendor.address
                model.notes = vendor.notes
                context.insert(model)
                model.checklists = vendor.checklistIDs.compactMap { checklists[$0] }
                vendors[vendor.id] = model
            }

            for event in contents.events {
                let model = Event(title: event.title, start: Date(), end: Date())
                model.id = event.id
                model.startText = event.startText
                model.endText = event.endText
                model.reminderMinutesBefore = event.reminderMinutesBefore
                model.customReminderText = event.customReminderText
                model.location = event.location
                model.notes = event.notes
                context.insert(model)
                model.category = categories[event.categoryID]
                model.vendors = event.vendorIDs.compactMap { vendors[$0] }
                model.checklists = event.checklistIDs.compactMap { checklists[$0] }
                newEvents.append(model)
            }

            try context.save()
        } catch {
            context.rollback()
            throw RestoreProblem.damaged
        }

        // The ready-made categories mustn't come back on top of the backup's.
        CategorySeeder.markStartersAdded(defaults)

        // This phone's settings (SRS R10.1).
        if let theme = ThemeMode(rawValue: contents.theme) {
            defaults.set(theme.rawValue, forKey: StorageKeys.themeMode)
        }
        if let colours = try? JSONEncoder().encode(contents.weddingColours) {
            defaults.set(colours, forKey: BackupKeys.weddingColours)
        }
        defaults.set(contents.accentColourID, forKey: BackupKeys.accentColourID)
        if restoreProfile {
            profile(of: contents)?.save(to: defaults)
        }

        // Reminders for the old plan go, and the restored plan's are set (SRS R9).
        for id in oldEventIDs { EventReminders.cancel(for: id) }
        for id in oldChecklistIDs { ChecklistReminders.cancel(for: id) }
        for event in newEvents { EventReminders.update(for: event) }
        for checklist in newChecklists { ChecklistReminders.update(for: checklist) }
    }

    /// The names and wedding date saved in a backup.
    static func profile(of contents: BackupContents) -> UserProfile? {
        UserProfile(
            partnerOneName: contents.profile.yourName,
            partnerTwoName: contents.profile.partnerName,
            weddingDate: contents.profile.weddingDate.flatMap(DayText.date(from:))
        )
    }

    private static func savedWeddingColours(_ defaults: UserDefaults) -> [BackupWeddingColour] {
        guard let data = defaults.data(forKey: BackupKeys.weddingColours) else { return [] }
        return (try? JSONDecoder().decode([BackupWeddingColour].self, from: data)) ?? []
    }
}
