//
//  BackupTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Backup and restore (SRS R10, test T-R10). The Android-style files below
/// were made outside this app, following docs/backup-format.md: deflated
/// zip entries with data descriptors, as Android's ZipOutputStream writes,
/// encrypted with PBKDF2 (1,000 rounds) and AES-256-GCM.
@MainActor
struct BackupTests {
    private let container: ModelContainer
    private let defaults: UserDefaults

    init() throws {
        container = try ModelContainer(
            for: AppModelContainer.schema,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        let suite = "BackupTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
    }

    private var context: ModelContext { container.mainContext }

    private static let androidCode = "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ"

    // MARK: Encryption

    @Test func pbkdf2MatchesTheReference() throws {
        let key = try PBKDF2.sha256(
            password: Data("ABCDEFGHJKLMNPQRSTUVWXYZ".utf8),
            salt: Data(0..<16),
            iterations: 1000,
            length: 32
        )
        #expect(key.map { String(format: "%02x", $0) }.joined()
            == "d0434dcc5c8be036bb4244b8d4d23aa6dc78f45282a0f6deb843ef82424a521d")
    }

    @Test func recoveryCodes() {
        let code = RecoveryCode.generate()
        #expect(code.count == 24)
        #expect(RecoveryCode.isValid(code))
        #expect(RecoveryCode.formatted("abcdefghjklmnpqrstuvwxyz") == "ABCD-EFGH-JKLM-NPQR-STUV-WXYZ")
        #expect(RecoveryCode.isValid("abcd efgh-jklm-npqr-stuv-wxyz"))
        // 0, O, 1 and I are left out; the length must be right.
        #expect(!RecoveryCode.isValid("ABCD-EFGH-JKLM-NPQR-STUV-WXY0"))
        #expect(!RecoveryCode.isValid("ABCD-EFGH"))
    }

    // MARK: Android backups (SRS R10.8)

    @Test func androidBackupRestoresWithIdenticalData() async throws {
        let opened = try BackupArchive.read(try #require(Data(base64Encoded: Self.encryptedAndroidBackup)))
        #expect(opened.isEncrypted)
        let data = try opened.decode(recoveryCode: Self.androidCode)
        #expect(data == Self.expectedData)

        try BackupContents.restore(data, into: context, restoreProfile: true, defaults: defaults)

        // Everything comes back out exactly as it went in.
        #expect(BackupContents.collect(from: context, defaults: defaults) == Self.expectedData)

        let events = try context.fetch(FetchDescriptor<Event>()).sortedByStart
        #expect(events.map(\.title) == ["Ceremony", "Reception party"])
        #expect(events[0].category?.id == "starter_ceremony")
        #expect(events[0].sortedVendors.map(\.name) == ["Florist"])
        #expect(events[1].customReminderText == "2027-04-17T18:00")
        let dj = try #require(try context.fetch(FetchDescriptor<Checklist>()).first { $0.title == "Hand to the DJ" })
        #expect(dj.dueDayText == "2027-04-17")
        #expect(dj.dueTimeMinutes == 18 * 60)
        #expect(dj.remind)
        #expect(dj.sortedItems.map(\.title) == ["Playlist", "Do-not-play list"])
        #expect(dj.sortedEvents.map(\.title) == ["Reception party"])
        #expect(UserProfile.loadSaved(from: defaults).coupleNames == "Alex & Sam")
        #expect(defaults.string(forKey: StorageKeys.themeMode) == "Dark")
    }

    @Test func plainBackupSkipsOtherFiles() throws {
        let opened = try BackupArchive.read(try #require(Data(base64Encoded: Self.plainAndroidBackup)))
        #expect(!opened.isEncrypted)
        #expect(try opened.decode() == Self.expectedData)
    }

    @Test func ownBackupRoundTrips() throws {
        try BackupContents.restore(Self.expectedData, into: context, restoreProfile: true, defaults: defaults)
        let data = BackupContents.collect(from: context, defaults: defaults)

        for encryption in [BackupArchive.Encryption.recoveryCode(Self.androidCode, iterations: 1000), .unencrypted] {
            let file = try BackupArchive.write(data, encryption: encryption, appVersion: "test")
            let opened = try BackupArchive.read(file)
            #expect(opened.manifest.format == "rockgel-backup")
            #expect(opened.manifest.version == 1)
            #expect(try opened.decode(recoveryCode: Self.androidCode) == data)
        }
    }

    @Test func cloudBackupUsesTheAccountKey() throws {
        let key = Data(repeating: 7, count: 32)
        let file = try BackupArchive.write(Self.expectedData, encryption: .accountKey(key), appVersion: "test")
        let opened = try BackupArchive.read(file)
        #expect(opened.needsAccountKey)
        #expect(opened.manifest.encryption?.kdf == "account-backup-key")
        #expect(try opened.decode(accountKey: key) == Self.expectedData)
        #expect(throws: RestoreProblem.wrongAccount) {
            try opened.decode(accountKey: Data(repeating: 8, count: 32))
        }
    }

    // MARK: Bad files (SRS R10.4)

    @Test func badFilesSayWhyAndChangeNothing() throws {
        try BackupContents.restore(Self.expectedData, into: context, restoreProfile: true, defaults: defaults)
        let before = BackupContents.collect(from: context, defaults: defaults)

        // A renamed image.
        #expect(throws: RestoreProblem.notABackup) {
            try BackupArchive.read(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A] + [UInt8](repeating: 0, count: 64)))
        }
        // A manifest with version 99.
        let newer = try #require(Data(base64Encoded: Self.newerVersionBackup))
        #expect(throws: RestoreProblem.newerVersion) {
            try BackupArchive.read(newer)
        }
        // The wrong recovery code.
        let opened = try BackupArchive.read(try #require(Data(base64Encoded: Self.encryptedAndroidBackup)))
        #expect(throws: RestoreProblem.wrongRecoveryCode) {
            try opened.decode(recoveryCode: "AAAA-AAAA-AAAA-AAAA-AAAA-AAAA")
        }
        // A cut-off file.
        let whole = try #require(Data(base64Encoded: Self.encryptedAndroidBackup))
        #expect(throws: RestoreProblem.damaged) {
            try BackupArchive.read(whole.prefix(whole.count / 2))
        }
        // A link to a checklist that isn't in the file.
        var broken = Self.expectedData
        broken.eventChecklistLinks.append(.init(eventId: broken.events[0].id, checklistId: UUID().uuidString.lowercased()))
        #expect(throws: RestoreProblem.damaged) {
            try BackupContents.restore(broken, into: context, restoreProfile: true, defaults: defaults)
        }
        // A date that isn't one.
        broken = Self.expectedData
        broken.events[0].start = "2027-02-30T10:00"
        #expect(throws: RestoreProblem.damaged) {
            try BackupContents.restore(broken, into: context, restoreProfile: true, defaults: defaults)
        }

        #expect(BackupContents.collect(from: context, defaults: defaults) == before)
    }

    @Test func secondRestoreReplacesLaterEdits() throws {
        try BackupContents.restore(Self.expectedData, into: context, restoreProfile: true, defaults: defaults)
        let added = Event(title: "Added later", start: .now, end: .now.addingTimeInterval(3600))
        context.insert(added)
        try context.save()

        try BackupContents.restore(Self.expectedData, into: context, restoreProfile: true, defaults: defaults)
        #expect(BackupContents.collect(from: context, defaults: defaults) == Self.expectedData)
    }

    @Test func missingOtherCategoryIsAdded() throws {
        var data = Self.expectedData
        data.categories.removeAll { $0.id == "other" }
        try BackupContents.restore(data, into: context, restoreProfile: false, defaults: defaults)
        let ids = try context.fetch(FetchDescriptor<EventCategory>()).map(\.id)
        #expect(ids.contains("other"))
    }

    // MARK: Values

    @Test func valuesAsTheFileWritesThem() {
        #expect(BackupValues.signedARGB(0xFFE86F92) == -1544302)
        #expect(BackupValues.argb(fromSigned: -1544302) == 0xFFE86F92)
        #expect(BackupValues.minutes(fromTime: "15:30") == 930)
        #expect(BackupValues.minutes(fromTime: "15:30:45") == 930)
        #expect(BackupValues.minutes(fromTime: "25:00") == nil)
        #expect(BackupValues.argb(fromHex: "#9CAF88") == 0xFF9CAF88)
        #expect(BackupValues.argb(fromHex: "#abc") == 0xFFAABBCC)
        #expect(BackupValues.argb(fromHex: "sage") == nil)
        #expect(BackupValues.hex(fromARGB: 0xFF9CAF88) == "#9CAF88")
        #expect(BackupValues.text(for: UUID(uuidString: "E0000000-0000-4000-8000-000000000001")!)
            == "e0000000-0000-4000-8000-000000000001")
        // An ID that isn't a UUID always gives the same one.
        #expect(BackupValues.uuid(for: "e1") == BackupValues.uuid(for: "e1"))
        #expect(BackupValues.uuid(for: "e1") != BackupValues.uuid(for: "e2"))
    }

    @Test func automaticBackupNames() throws {
        let date = try #require(BackupValues.date(fromTimestamp: "2026-12-06T15:30:00Z"))
        #expect(BackupService.autoBackupFileName(for: date) == "rockgel-auto-backup-20261206-153000.zip")
        #expect(BackupService.isAutoBackupFileName("rockgel-auto-backup-20261206-153000.zip"))
        #expect(!BackupService.isAutoBackupFileName("rockgel-backup-2026-12-06.zip"))
    }

    @Test func zipWithMoreThanSixteenFilesIsRefused() {
        let entries = (0..<17).map { ZipArchive.Entry(name: "file\($0)", data: Data()) }
        #expect(throws: RestoreProblem.notABackup) {
            try BackupArchive.read(ZipArchive.write(entries))
        }
    }

    // MARK: Fixtures

    private static let expectedData: BackupData = {
        try! JSONDecoder().decode(BackupData.self, from: Data(expectedJSON.utf8))
    }()

    private static let expectedJSON = #"""
{
  "profile": {
    "partnerOneName": "Alex",
    "partnerTwoName": "Sam",
    "weddingDate": "2027-04-17"
  },
  "settings": {
    "theme": "Dark",
    "accentColourId": "c0000000-0000-4000-8000-000000000001"
  },
  "categories": [
    {
      "id": "other",
      "name": "Other",
      "color": -7829368,
      "emoji": "📌"
    },
    {
      "id": "starter_ceremony",
      "name": "Ceremony",
      "color": -1023342,
      "emoji": "💍"
    }
  ],
  "events": [
    {
      "id": "e0000000-0000-4000-8000-000000000001",
      "title": "Ceremony",
      "start": "2027-04-17T15:00",
      "end": "2027-04-17T15:30",
      "categoryId": "starter_ceremony",
      "reminderMinutesBefore": 30,
      "customReminderAt": null,
      "location": "Lakeside Chapel",
      "notes": "Bring rings"
    },
    {
      "id": "e0000000-0000-4000-8000-000000000002",
      "title": "Reception party",
      "start": "2027-04-17T19:15",
      "end": "2027-04-18T00:30",
      "categoryId": "other",
      "reminderMinutesBefore": null,
      "customReminderAt": "2027-04-17T18:00",
      "location": "",
      "notes": ""
    }
  ],
  "vendors": [
    {
      "id": "f0000000-0000-4000-8000-000000000001",
      "name": "Florist",
      "emoji": "💐",
      "phone": "555-0107",
      "textable": true,
      "email": "flowers@example.com",
      "address": "1 Main St",
      "notes": "Peonies"
    }
  ],
  "checklists": [
    {
      "id": "a0000000-0000-4000-8000-000000000001",
      "title": "Hand to the DJ"
    },
    {
      "id": "a0000000-0000-4000-8000-000000000002",
      "title": "Pay vendors"
    }
  ],
  "checklistItems": [
    {
      "id": "b0000000-0000-4000-8000-000000000001",
      "checklistId": "a0000000-0000-4000-8000-000000000001",
      "title": "Playlist",
      "checked": true,
      "position": 0
    },
    {
      "id": "b0000000-0000-4000-8000-000000000002",
      "checklistId": "a0000000-0000-4000-8000-000000000001",
      "title": "Do-not-play list",
      "checked": false,
      "position": 1
    }
  ],
  "checklistDates": [
    {
      "checklistId": "a0000000-0000-4000-8000-000000000001",
      "date": "2027-04-17",
      "time": "18:00",
      "remind": true
    },
    {
      "checklistId": "a0000000-0000-4000-8000-000000000002",
      "date": "2027-04-10",
      "time": null,
      "remind": false
    }
  ],
  "eventVendorLinks": [
    {
      "eventId": "e0000000-0000-4000-8000-000000000001",
      "vendorId": "f0000000-0000-4000-8000-000000000001"
    }
  ],
  "eventChecklistLinks": [
    {
      "eventId": "e0000000-0000-4000-8000-000000000002",
      "checklistId": "a0000000-0000-4000-8000-000000000001"
    }
  ],
  "vendorChecklistLinks": [
    {
      "vendorId": "f0000000-0000-4000-8000-000000000001",
      "checklistId": "a0000000-0000-4000-8000-000000000002"
    }
  ],
  "weddingColours": [
    {
      "id": "c0000000-0000-4000-8000-000000000001",
      "color": "#9CAF88",
      "name": "Sage",
      "position": 1765040000000
    }
  ]
}
"""#

    private static let encryptedAndroidBackup = """
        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
        """.filter { !$0.isWhitespace }

    private static let plainAndroidBackup = """
        UEsDBBQACAAIAEh7jl0AAAAAAAAAAAAAAAANAAAAbWFuaWZlc3QuanNvbqtWSssvyk0sUbJSUCrKT85OT83RTUpMzi4tUNJRUCpL
        LSrOzM8DShoCeclFqYklqSmOYMVGBkZmuoZGugZmIYamVsYGVgYGUSAtiQUFYXBdSgZ6JnrGxiDx1LzkosqCEoh4XmlOTi0AUEsH
        CBrIAnJoAAAAewAAAFBLAwQUAAgACABIe45dAAAAAAAAAAAAAAAACQAAAG5vdGVzLnR4dMtMz8svSk0BAFBLBwhOQdTWCQAAAAcA
        AABQSwMEFAAIAAgASHuOXQAAAAAAAAAAAAAAAAkAAABkYXRhLmpzb26tVtFO2zAU/ZUoe10mJ21p4GnQCq0TDARoLxOaTHJLvbp2
        5LiDCvUPmDRtH7Bf3CfMvnHamBYprZaHqL03Pvfc43OdPIWFkmPGITwKnsKCKi1AXQj4RGc2FB5zeAzfBnXm5kHWmWs6s4kHyHMm
        7odUYzQhST8i3Sjuh0uTLUFrky0RXU+gWjqkamrX0iwDoQeSy7ka5TaTkeqK8Na1t7T+664YgTNT714qBhb6y1PIcLk0JZRFFo7k
        RR3ITBFlIlE/TQ47B6kJwUx+Y/ahv39+P1vQGqXUpllQXzNQ5hmxaAIOGrEVZkySTqeb+Ji/foTLWxv6bnr0WEKbJs1KzTTfKIrk
        fKVv4t4RITYJIt9MdTDlBFuMXm3R/GIiB3XOxFxDeQJjqWz5DrHL56WWsyv3yLFlIOacmwyXBppJYWHP6BRKlkMwmNACOAonNe5R
        eKKMEQKFbmiI3UKMxBPjCjIobMHAevJ1TQ6P4t42TdIbQrZqsjLPa0K4hrdI4RVO3WY0hfGUqHxhbJFL5Rlj3NIYtRlPjf9YqcMX
        xvuJAzuRAh/q9XoRiUkfRYRHTe9QR63mgOso41ibywdQ5Xt4pLOCw7tM4njTPFdQIu04OKdMBNfaa+YSpLBTiD1lE8im3FDy2qK7
        +v0DFXmgZWA2JBh+bLqlBZTvlku6CGqlfYojDTOP5l1LmmuE/bq75HTB3bYhFuTr/ShkyZxpSKPvFtyS/8FtKCOzs1FhKAabHMeU
        ly9Ixr6o9jXgRN2TSr75IkGCleNXw1XNqNMNhdq9XrK1HmnUcxO/KoYCrE/1z2isMyamrmeMjnY65CtzjtrP/7r8oO54bwZ7e6Zx
        gm1jsXNTe9FIKhruC6T6jPAmutXXRONFHr45HByfpmnzjL2m9xC+8Hz/oEe6DmB5u/wHUEsHCKNTMWGtAgAARAkAAFBLAQIUAxQA
        CAAIAEh7jl0ayAJyaAAAAHsAAAANAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5qc29uUEsBAhQDFAAIAAgASHuOXU5B1NYJAAAA
        BwAAAAkAAAAAAAAAAAAAAIABowAAAG5vdGVzLnR4dFBLAQIUAxQACAAIAEh7jl2jUzFhrQIAAEQJAAAJAAAAAAAAAAAAAACAAeMA
        AABkYXRhLmpzb25QSwUGAAAAAAMAAwCpAAAAxwMAAAAA
        """.filter { !$0.isWhitespace }

    private static let newerVersionBackup = """
        UEsDBBQACAAIAEh7jl0AAAAAAAAAAAAAAAANAAAAbWFuaWZlc3QuanNvbqtWSssvyk0sUbJSUCrKT85OT83RTUpMzi4tUNJRUCpL
        LSrOzM8DSlpaArnJRamJJakpjmDVRgZGZrqGRroGZiGGplbGBlYGBlEgPYkFBWFwbUoGeiZ6xsYg8dS85KLKghKIeF5pTk4tAFBL
        Bwg3xqRyaQAAAHwAAABQSwMEFAAIAAgASHuOXQAAAAAAAAAAAAAAAAkAAABkYXRhLmpzb26tVtFO2zAU/ZUoe10mJ21p4GnQCq0T
        DARoLxOaTHJLvbp25LiDCvUPmDRtH7Bf3CfMvnHamBYprZaHqL03Pvfc43OdPIWFkmPGITwKnsKCKi1AXQj4RGc2FB5zeAzfBnXm
        5kHWmWs6s4kHyHMm7odUYzQhST8i3Sjuh0uTLUFrky0RXU+gWjqkamrX0iwDoQeSy7ka5TaTkeqK8Na1t7T+664YgTNT714qBhb6
        y1PIcLk0JZRFFo7kRR3ITBFlIlE/TQ47B6kJwUx+Y/ahv39+P1vQGqXUpllQXzNQ5hmxaAIOGrEVZkySTqeb+Ji/foTLWxv6bnr0
        WEKbJs1KzTTfKIrkfKVv4t4RITYJIt9MdTDlBFuMXm3R/GIiB3XOxFxDeQJjqWz5DrHL56WWsyv3yLFlIOacmwyXBppJYWHP6BRK
        lkMwmNACOAonNe5ReKKMEQKFbmiI3UKMxBPjCjIobMHAevJ1TQ6P4t42TdIbQrZqsjLPa0K4hrdI4RVO3WY0hfGUqHxhbJFL5Rlj
        3NIYtRlPjf9YqcMXxvuJAzuRAh/q9XoRiUkfRYRHTe9QR63mgOso41ibywdQ5Xt4pLOCw7tM4njTPFdQIu04OKdMBNfaa+YSpLBT
        iD1lE8im3FDy2qK7+v0DFXmgZWA2JBh+bLqlBZTvlku6CGqlfYojDTOP5l1LmmuE/bq75HTB3bYhFuTr/ShkyZxpSKPvFtyS/8Ft
        KCOzs1FhKAabHMeUly9Ixr6o9jXgRN2TSr75IkGCleNXw1XNqNMNhdq9XrK1HmnUcxO/KoYCrE/1z2isMyamrmeMjnY65CtzjtrP
        /7r8oO54bwZ7e6Zxgm1jsXNTe9FIKhruC6T6jPAmutXXRONFHr45HByfpmnzjL2m9xC+8Hz/oEe6DmB5u/wHUEsHCKNTMWGtAgAA
        RAkAAFBLAQIUAxQACAAIAEh7jl03xqRyaQAAAHwAAAANAAAAAAAAAAAAAACAAQAAAABtYW5pZmVzdC5qc29uUEsBAhQDFAAIAAgA
        SHuOXaNTMWGtAgAARAkAAAkAAAAAAAAAAAAAAIABpAAAAGRhdGEuanNvblBLBQYAAAAAAgACAHIAAACIAwAAAAA=
        """.filter { !$0.isWhitespace }
}
