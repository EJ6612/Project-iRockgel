//
//  BackupTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Backup and restore (SRS R10, test T-R10): a backup restores with
/// identical data, a restore replaces later edits, and each kind of bad
/// file gives its own reason and changes nothing.
@MainActor
struct BackupTests {
    private let source: ModelContainer
    private let defaults: UserDefaults
    private let code = "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ"

    init() throws {
        source = try Self.emptyContainer()
        defaults = try #require(UserDefaults(suiteName: "BackupTests-\(UUID().uuidString)"))
        UserProfile(
            partnerOneName: "Alex",
            partnerTwoName: "Sam",
            weddingDate: DayText.date(from: "2027-04-17")
        ).save(to: defaults)
        defaults.set(ThemeMode.dark.rawValue, forKey: StorageKeys.themeMode)

        // Part of the demo wedding (SRS Tables 4.1 to 4.4).
        let context = source.mainContext
        let ceremonyCategory = EventCategory(id: "starter_ceremony", name: "Ceremony", colorARGB: 0xFFF06292, emoji: "💍")
        let other = EventCategory(style: .otherDefault)
        context.insert(ceremonyCategory)
        context.insert(other)

        let ceremony = Event(title: "Ceremony", start: Date(), end: Date())
        ceremony.startText = "2027-04-17T15:00"
        ceremony.endText = "2027-04-17T15:30"
        ceremony.category = ceremonyCategory
        ceremony.reminderMinutesBefore = 30
        ceremony.location = "Chapel"
        ceremony.notes = "Rings with the best man"
        let photos = Event(title: "Family photos", start: Date(), end: Date())
        photos.startText = "2027-04-17T15:45"
        photos.endText = "2027-04-17T16:30"
        photos.customReminderText = "2027-04-17T15:15"
        context.insert(ceremony)
        context.insert(photos)

        let photographer = Vendor(name: "Photographer")
        photographer.emoji = "📷"
        photographer.phone = "555-0100"
        photographer.isTextable = true
        context.insert(photographer)

        let shotList = Checklist(title: "Shot list")
        shotList.dueDayText = "2027-04-10"
        shotList.dueTimeMinutes = 9 * 60 + 30
        shotList.remind = true
        context.insert(shotList)
        let item = ChecklistItem(title: "Grandparents", position: 0)
        context.insert(item)
        item.checklist = shotList
        item.isComplete = true

        ceremony.vendors = [photographer]
        photos.vendors = [photographer]
        photos.checklists = [shotList]
        photographer.checklists = [shotList]
        try context.save()
    }

    private static func emptyContainer() throws -> ModelContainer {
        try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }

    private func backup(recoveryCode: String?) throws -> Data {
        try BackupArchive.write(
            BackupStore.collect(from: source.mainContext, defaults: defaults),
            appVersion: "test",
            recoveryCode: recoveryCode,
            iterations: 1_000
        )
    }

    private func restore(_ file: Data, code: String?, into container: ModelContainer, defaults: UserDefaults) throws {
        let data = try BackupArchive.read(file).decode(recoveryCode: code)
        try BackupStore.restore(BackupContents(data), restoreProfile: true, in: container.mainContext, defaults: defaults)
    }

    @Test func restoresIdenticalData() throws {
        let target = try Self.emptyContainer()
        let targetDefaults = try #require(UserDefaults(suiteName: "BackupTests-\(UUID().uuidString)"))
        try restore(try backup(recoveryCode: code), code: code, into: target, defaults: targetDefaults)

        // The same data, read back out, is the same backup.
        let original = try BackupStore.collect(from: source.mainContext, defaults: defaults)
        let restored = try BackupStore.collect(from: target.mainContext, defaults: targetDefaults)
        #expect(restored.events.sorted { $0.id < $1.id } == original.events.sorted { $0.id < $1.id })
        #expect(restored.vendors == original.vendors)
        #expect(restored.checklists == original.checklists)
        #expect(restored.checklistItems == original.checklistItems)
        #expect(restored.checklistDates == original.checklistDates)
        #expect(Set(restored.eventVendorLinks) == Set(original.eventVendorLinks))
        #expect(Set(restored.eventChecklistLinks) == Set(original.eventChecklistLinks))
        #expect(Set(restored.vendorChecklistLinks) == Set(original.vendorChecklistLinks))
        #expect(Set(restored.categories.map(\.id)) == Set(original.categories.map(\.id)))
        #expect(restored.profile == original.profile)
        #expect(restored.settings.theme == "Dark")
    }

    @Test func restoreReplacesLaterEdits() throws {
        let file = try backup(recoveryCode: nil)
        let context = source.mainContext
        let extra = Vendor(name: "Florist")
        context.insert(extra)
        let ceremony = try #require(try context.fetch(FetchDescriptor<Event>()).first { $0.title == "Ceremony" })
        ceremony.title = "Wedding"
        try context.save()

        try restore(file, code: nil, into: source, defaults: defaults)
        let events = try context.fetch(FetchDescriptor<Event>())
        #expect(Set(events.map(\.title)) == ["Ceremony", "Family photos"])
        #expect(try context.fetch(FetchDescriptor<Vendor>()).map(\.name) == ["Photographer"])
    }

    @Test func badFilesSayWhyAndChangeNothing() throws {
        let good = try backup(recoveryCode: code)
        let before = try BackupStore.collect(from: source.mainContext, defaults: defaults)

        // A renamed image.
        #expect(throws: RestoreProblem.notABackup) {
            try restore(Data([UInt8]([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + [UInt8](repeating: 7, count: 300)),
                        code: nil, into: source, defaults: defaults)
        }
        // A manifest with version 99.
        var manifest = BackupManifest(createdAt: "2026-12-19T00:00:00Z", appVersion: "test", encryption: nil)
        manifest.version = 99
        let newer = ZipArchive.write([
            .init(name: "manifest.json", data: try JSONEncoder().encode(manifest)),
            .init(name: "data.json", data: Data("{}".utf8))
        ])
        #expect(throws: RestoreProblem.newerVersion) {
            try restore(newer, code: nil, into: source, defaults: defaults)
        }
        // The wrong recovery code.
        #expect(throws: RestoreProblem.wrongRecoveryCode) {
            try restore(good, code: "ABCD-EFGH-JKLM-NPQR-STUV-WXY2", into: source, defaults: defaults)
        }
        // A cut-off file.
        #expect(throws: RestoreProblem.damaged) {
            try restore(good.prefix(good.count / 2), code: code, into: source, defaults: defaults)
        }

        let after = try BackupStore.collect(from: source.mainContext, defaults: defaults)
        #expect(after.events.sorted { $0.id < $1.id } == before.events.sorted { $0.id < $1.id })
        #expect(after.vendors == before.vendors)
        #expect(after.checklistItems == before.checklistItems)
        #expect(after.profile == before.profile)
    }

    @Test func messagesDiffer() {
        let problems: [RestoreProblem] = [.notABackup, .newerVersion, .wrongRecoveryCode, .damaged]
        #expect(Set(problems.map { $0.message(appName: "Rockgel") }).count == problems.count)
    }

    @Test func autoBackupNamesSortByTime() throws {
        let earlier = AutoBackup.fileName(for: Date(timeIntervalSince1970: 1_765_000_000))
        let later = AutoBackup.fileName(for: Date(timeIntervalSince1970: 1_765_100_000))
        #expect(AutoBackup.isAutoBackupName(earlier))
        #expect(earlier < later)
        #expect(!AutoBackup.isAutoBackupName("rockgel-backup-2026-12-06.zip"))
    }

    @Test func dailyBackupIsDueOnTheNextDay() throws {
        defaults.set(AutoBackupFrequency.daily.rawValue, forKey: BackupKeys.autoFrequency)
        defaults.set(Data([1]), forKey: BackupKeys.autoFolderBookmark)
        let now = Date()
        defaults.set(now.timeIntervalSince1970, forKey: BackupKeys.lastAutoBackupAt)
        #expect(!AutoBackup.isDue(now: now, defaults: defaults))
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: now))
        #expect(AutoBackup.isDue(now: tomorrow, defaults: defaults))

        defaults.set(AutoBackupFrequency.weekly.rawValue, forKey: BackupKeys.autoFrequency)
        #expect(!AutoBackup.isDue(now: tomorrow, defaults: defaults))
    }
}
