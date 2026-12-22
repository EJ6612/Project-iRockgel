//
//  BackupFormat.swift
//  Project iRockgel
//

import Foundation

/*
 * What a backup file holds (SRS R10.1), as described in the backup format
 * document (docs/backup-format.md in the Android repository), so a backup
 * made by either app restores in the other (SRS R10.8).
 *
 * These types are separate from the SwiftData models, so the file stays the
 * same when the models change. Dates and times are ISO-8601 text, e.g.
 * "2027-04-17", "15:30" and "2027-04-17T15:30". Every field is written,
 * nulls included, and a missing field reads as its default, as on Android.
 */

/// manifest.json: what the file is, and how its data is stored.
struct BackupManifest: Codable, Equatable {
    /// The only value allowed in `format`.
    static let formatName = "rockgel-backup"

    /// The newest format version this app writes and reads (SRS R10.3).
    static let currentVersion = 1

    var format = BackupManifest.formatName
    var version = BackupManifest.currentVersion
    /// When the backup was made, in UTC, e.g. "2026-12-06T15:30:00Z".
    var createdAt: String
    /// The app version that made it. For troubleshooting only.
    var appVersion: String
    /// How data.json.enc is encrypted, or nil if the data is in data.json.
    var encryption: BackupEncryption?

    init(createdAt: String, appVersion: String, encryption: BackupEncryption?) {
        self.createdAt = createdAt
        self.appVersion = appVersion
        self.encryption = encryption
    }

    private enum CodingKeys: String, CodingKey {
        case format, version, createdAt, appVersion, encryption
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        format = try container.decode(String.self, forKey: .format)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? Self.currentVersion
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        appVersion = try container.decodeIfPresent(String.self, forKey: .appVersion) ?? ""
        encryption = try container.decodeIfPresent(BackupEncryption.self, forKey: .encryption)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(version, forKey: .version)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(appVersion, forKey: .appVersion)
        try container.encode(encryption, forKey: .encryption)
    }
}

/// How the data is encrypted. A recovery code's key comes from PBKDF2 with
/// `iterations` and `salt`.
struct BackupEncryption: Codable, Equatable {
    static let aes256GCM = "AES-256-GCM"
    static let pbkdf2SHA256 = "PBKDF2-HMAC-SHA256"

    var cipher = BackupEncryption.aes256GCM
    var kdf = BackupEncryption.pbkdf2SHA256
    var iterations = 0
    /// Base64, standard alphabet with padding.
    var salt = ""

    init(iterations: Int, salt: String) {
        self.iterations = iterations
        self.salt = salt
    }

    private enum CodingKeys: String, CodingKey { case cipher, kdf, iterations, salt }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cipher = try container.decodeIfPresent(String.self, forKey: .cipher) ?? Self.aes256GCM
        kdf = try container.decodeIfPresent(String.self, forKey: .kdf) ?? Self.pbkdf2SHA256
        iterations = try container.decodeIfPresent(Int.self, forKey: .iterations) ?? 0
        salt = try container.decodeIfPresent(String.self, forKey: .salt) ?? ""
    }
}

/// data.json: everything in the app.
struct BackupData: Codable, Equatable {
    var profile = BackupProfile()
    var settings = BackupSettings()
    var categories: [BackupCategory] = []
    var events: [BackupEvent] = []
    var vendors: [BackupVendor] = []
    var checklists: [BackupChecklist] = []
    var checklistItems: [BackupChecklistItem] = []
    var checklistDates: [BackupChecklistDate] = []
    var eventVendorLinks: [BackupEventVendorLink] = []
    var eventChecklistLinks: [BackupEventChecklistLink] = []
    var vendorChecklistLinks: [BackupVendorChecklistLink] = []
    var weddingColours: [BackupWeddingColour] = []

    init() {}

    private enum CodingKeys: String, CodingKey {
        case profile, settings, categories, events, vendors, checklists, checklistItems, checklistDates
        case eventVendorLinks, eventChecklistLinks, vendorChecklistLinks, weddingColours
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Android requires the profile; every list may be missing.
        profile = try c.decode(BackupProfile.self, forKey: .profile)
        settings = try c.decodeIfPresent(BackupSettings.self, forKey: .settings) ?? BackupSettings()
        categories = try c.decodeIfPresent([BackupCategory].self, forKey: .categories) ?? []
        events = try c.decodeIfPresent([BackupEvent].self, forKey: .events) ?? []
        vendors = try c.decodeIfPresent([BackupVendor].self, forKey: .vendors) ?? []
        checklists = try c.decodeIfPresent([BackupChecklist].self, forKey: .checklists) ?? []
        checklistItems = try c.decodeIfPresent([BackupChecklistItem].self, forKey: .checklistItems) ?? []
        checklistDates = try c.decodeIfPresent([BackupChecklistDate].self, forKey: .checklistDates) ?? []
        eventVendorLinks = try c.decodeIfPresent([BackupEventVendorLink].self, forKey: .eventVendorLinks) ?? []
        eventChecklistLinks = try c.decodeIfPresent([BackupEventChecklistLink].self, forKey: .eventChecklistLinks) ?? []
        vendorChecklistLinks = try c.decodeIfPresent([BackupVendorChecklistLink].self, forKey: .vendorChecklistLinks) ?? []
        weddingColours = try c.decodeIfPresent([BackupWeddingColour].self, forKey: .weddingColours) ?? []
    }
}

/// `yourName` is saved as "partnerOneName": the person whose phone made it.
struct BackupProfile: Codable, Equatable {
    var yourName = ""
    var partnerName = ""
    /// "2027-04-17", or nil.
    var weddingDate: String?

    init(yourName: String = "", partnerName: String = "", weddingDate: String? = nil) {
        self.yourName = yourName
        self.partnerName = partnerName
        self.weddingDate = weddingDate
    }

    private enum CodingKeys: String, CodingKey {
        case yourName = "partnerOneName"
        case partnerName = "partnerTwoName"
        case weddingDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        yourName = try c.decodeIfPresent(String.self, forKey: .yourName) ?? ""
        partnerName = try c.decodeIfPresent(String.self, forKey: .partnerName) ?? ""
        weddingDate = try c.decodeIfPresent(String.self, forKey: .weddingDate)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(yourName, forKey: .yourName)
        try c.encode(partnerName, forKey: .partnerName)
        try c.encode(weddingDate, forKey: .weddingDate)
    }
}

/// This phone's own settings, which aren't synced.
struct BackupSettings: Codable, Equatable {
    /// "Light", "Dark" or "System".
    var theme = "System"
    /// The wedding colour chosen as the accent (SRS S6.2), or nil.
    var accentColourId: String?

    init(theme: String = "System", accentColourId: String? = nil) {
        self.theme = theme
        self.accentColourId = accentColourId
    }

    private enum CodingKeys: String, CodingKey { case theme, accentColourId }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(String.self, forKey: .theme) ?? "System"
        accentColourId = try c.decodeIfPresent(String.self, forKey: .accentColourId)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(theme, forKey: .theme)
        try c.encode(accentColourId, forKey: .accentColourId)
    }
}

/// A wedding colour (SRS S6.1). `color` is "#RRGGBB".
struct BackupWeddingColour: Codable, Equatable {
    var id: String
    var color: String
    var name = ""
    var position: Int64 = 0

    init(id: String, color: String, name: String = "", position: Int64 = 0) {
        self.id = id
        self.color = color
        self.name = name
        self.position = position
    }

    private enum CodingKeys: String, CodingKey { case id, color, name, position }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        color = try c.decode(String.self, forKey: .color)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        position = try c.decodeIfPresent(Int64.self, forKey: .position) ?? 0
    }

    /// True for "#RRGGBB" or "#RGB", the colours a reader accepts.
    var isValidColour: Bool {
        guard color.hasPrefix("#") else { return false }
        let digits = color.dropFirst()
        return (digits.count == 6 || digits.count == 3) && digits.allSatisfy(\.isHexDigit)
    }
}

struct BackupCategory: Codable, Equatable {
    var id: String
    var name: String
    /// ARGB as a signed 32-bit number, e.g. -1544302 for 0xFFE86F92.
    var color: Int32
    var emoji: String
}

struct BackupEvent: Codable, Equatable {
    var id: String
    var title: String
    var start: String
    var end: String
    var categoryId: String
    var reminderMinutesBefore: Int?
    var customReminderAt: String?
    var location = ""
    var notes = ""

    init(id: String, title: String, start: String, end: String, categoryId: String,
         reminderMinutesBefore: Int? = nil, customReminderAt: String? = nil,
         location: String = "", notes: String = "") {
        self.id = id
        self.title = title
        self.start = start
        self.end = end
        self.categoryId = categoryId
        self.reminderMinutesBefore = reminderMinutesBefore
        self.customReminderAt = customReminderAt
        self.location = location
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, start, end, categoryId, reminderMinutesBefore, customReminderAt, location, notes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        start = try c.decode(String.self, forKey: .start)
        end = try c.decode(String.self, forKey: .end)
        categoryId = try c.decode(String.self, forKey: .categoryId)
        reminderMinutesBefore = try c.decodeIfPresent(Int.self, forKey: .reminderMinutesBefore)
        customReminderAt = try c.decodeIfPresent(String.self, forKey: .customReminderAt)
        location = try c.decodeIfPresent(String.self, forKey: .location) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        try c.encode(categoryId, forKey: .categoryId)
        try c.encode(reminderMinutesBefore, forKey: .reminderMinutesBefore)
        try c.encode(customReminderAt, forKey: .customReminderAt)
        try c.encode(location, forKey: .location)
        try c.encode(notes, forKey: .notes)
    }
}

struct BackupVendor: Codable, Equatable {
    var id: String
    var name: String
    var emoji: String
    var phone = ""
    var textable = false
    var email = ""
    var address = ""
    var notes = ""

    init(id: String, name: String, emoji: String, phone: String = "", textable: Bool = false,
         email: String = "", address: String = "", notes: String = "") {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.phone = phone
        self.textable = textable
        self.email = email
        self.address = address
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey { case id, name, emoji, phone, textable, email, address, notes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        emoji = try c.decode(String.self, forKey: .emoji)
        phone = try c.decodeIfPresent(String.self, forKey: .phone) ?? ""
        textable = try c.decodeIfPresent(Bool.self, forKey: .textable) ?? false
        email = try c.decodeIfPresent(String.self, forKey: .email) ?? ""
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

struct BackupChecklist: Codable, Equatable {
    var id: String
    var title: String
}

struct BackupChecklistItem: Codable, Equatable {
    var id: String
    var checklistId: String
    var title: String
    var checked = false
    var position = 0

    init(id: String, checklistId: String, title: String, checked: Bool = false, position: Int = 0) {
        self.id = id
        self.checklistId = checklistId
        self.title = title
        self.checked = checked
        self.position = position
    }

    private enum CodingKeys: String, CodingKey { case id, checklistId, title, checked, position }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        checklistId = try c.decode(String.self, forKey: .checklistId)
        title = try c.decode(String.self, forKey: .title)
        checked = try c.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
    }
}

struct BackupChecklistDate: Codable, Equatable {
    var checklistId: String
    /// "2027-04-16".
    var date: String
    /// "08:15", or nil for no time.
    var time: String?
    var remind = false

    init(checklistId: String, date: String, time: String? = nil, remind: Bool = false) {
        self.checklistId = checklistId
        self.date = date
        self.time = time
        self.remind = remind
    }

    private enum CodingKeys: String, CodingKey { case checklistId, date, time, remind }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        checklistId = try c.decode(String.self, forKey: .checklistId)
        date = try c.decode(String.self, forKey: .date)
        time = try c.decodeIfPresent(String.self, forKey: .time)
        remind = try c.decodeIfPresent(Bool.self, forKey: .remind) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(checklistId, forKey: .checklistId)
        try c.encode(date, forKey: .date)
        try c.encode(time, forKey: .time)
        try c.encode(remind, forKey: .remind)
    }
}

struct BackupEventVendorLink: Codable, Equatable, Hashable {
    var eventId: String
    var vendorId: String
}

struct BackupEventChecklistLink: Codable, Equatable, Hashable {
    var eventId: String
    var checklistId: String
}

struct BackupVendorChecklistLink: Codable, Equatable, Hashable {
    var vendorId: String
    var checklistId: String
}

// MARK: - The file

/// Why a backup couldn't be restored (SRS R10.4).
enum RestoreProblem: Error, Equatable {
    /// The file isn't a backup from this app.
    case notABackup
    /// Made by a newer version of the app (SRS R10.3).
    case newerVersion
    /// Encrypted, and the recovery code is missing or wrong.
    case wrongRecoveryCode
    /// A backup, but parts of it are missing or broken.
    case damaged

    /// What the app tells the user. Each ends by saying nothing changed.
    func message(appName: String) -> String {
        switch self {
        case .notABackup:
            "This file isn't a \(appName) backup. Nothing was changed."
        case .newerVersion:
            "This backup was made by a newer version of \(appName). Update the app, then try again. Nothing was changed."
        case .wrongRecoveryCode:
            "Wrong recovery code. Nothing was changed."
        case .damaged:
            "This backup is damaged and can't be restored. Nothing was changed."
        }
    }
}

/// Reads and writes backup files: a .zip holding manifest.json and either
/// data.json or, when encrypted, data.json.enc.
enum BackupArchive {
    static let manifestFile = "manifest.json"
    static let dataFile = "data.json"
    static let encryptedDataFile = "data.json.enc"

    // Limits on what is read, the same as Android's, so a damaged or hostile
    // file can't use up the phone's memory.
    static let maxManifestBytes = 64 * 1024
    static let maxDataBytes = 32 * 1024 * 1024
    static let maxEntries = 16

    /// - Parameters:
    ///   - recoveryCode: encrypts the data with this code; nil leaves it unencrypted.
    ///   - createdAt: when the backup was made.
    static func write(
        _ data: BackupData,
        appVersion: String,
        createdAt: Date = Date(),
        recoveryCode: String?,
        iterations: Int = BackupCrypto.defaultIterations
    ) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let dataBytes = try encoder.encode(data)

        let encryption: BackupEncryption?
        let payload: Data
        if let recoveryCode {
            let salt = BackupCrypto.newSalt()
            encryption = BackupEncryption(iterations: iterations, salt: salt.base64EncodedString())
            payload = try BackupCrypto.encrypt(dataBytes, code: recoveryCode, salt: salt, iterations: iterations)
        } else {
            encryption = nil
            payload = dataBytes
        }

        let manifest = BackupManifest(
            createdAt: timestamp(createdAt),
            appVersion: appVersion,
            encryption: encryption
        )
        return ZipArchive.write([
            .init(name: manifestFile, data: try encoder.encode(manifest)),
            .init(name: encryption == nil ? dataFile : encryptedDataFile, data: payload)
        ], modified: createdAt)
    }

    /// Reads a backup file without decrypting it yet.
    ///
    /// - Throws: `RestoreProblem` if it isn't a backup, is from a newer app,
    ///   or is damaged.
    static func read(_ file: Data) throws -> OpenedBackup {
        let entries: [String: Data]
        do {
            entries = try ZipArchive.read(
                file,
                wanted: [manifestFile: maxManifestBytes, dataFile: maxDataBytes, encryptedDataFile: maxDataBytes],
                maxEntries: maxEntries
            )
        } catch ZipArchive.ZipError.notAZip {
            throw RestoreProblem.notABackup
        } catch ZipArchive.ZipError.unsupported {
            throw RestoreProblem.notABackup
        } catch {
            throw RestoreProblem.damaged
        }

        guard let manifestBytes = entries[manifestFile],
              let manifest = try? JSONDecoder().decode(BackupManifest.self, from: manifestBytes),
              manifest.format == BackupManifest.formatName
        else { throw RestoreProblem.notABackup }

        guard manifest.version <= BackupManifest.currentVersion else { throw RestoreProblem.newerVersion }

        guard let encryption = manifest.encryption else {
            guard let data = entries[dataFile] else { throw RestoreProblem.damaged }
            return OpenedBackup(manifest: manifest, payload: data)
        }
        // Only the methods this app knows (a cloud backup of an older Android
        // version, with "account-backup-key", included): others need a newer app.
        guard encryption.cipher == BackupEncryption.aes256GCM,
              encryption.kdf == BackupEncryption.pbkdf2SHA256
        else { throw RestoreProblem.newerVersion }
        guard BackupCrypto.allowedIterations.contains(encryption.iterations) else { throw RestoreProblem.damaged }
        guard let sealed = entries[encryptedDataFile] else { throw RestoreProblem.damaged }
        return OpenedBackup(manifest: manifest, payload: sealed)
    }

    /// e.g. "2026-12-06T15:30:00Z".
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// A backup file that has been read but not yet decrypted.
struct OpenedBackup {
    let manifest: BackupManifest
    fileprivate let payload: Data

    /// True if a recovery code is needed to read it.
    var isEncrypted: Bool { manifest.encryption != nil }

    /// Decrypts (if needed) and reads the data.
    ///
    /// - Throws: `RestoreProblem.wrongRecoveryCode` if the code is missing or
    ///   wrong, or `.damaged` if the data can't be read.
    func decode(recoveryCode: String?) throws -> BackupData {
        let plain: Data
        if let encryption = manifest.encryption {
            guard let recoveryCode else { throw RestoreProblem.wrongRecoveryCode }
            guard let salt = Data(base64Encoded: encryption.salt) else { throw RestoreProblem.damaged }
            do {
                plain = try BackupCrypto.decrypt(payload, code: recoveryCode, salt: salt,
                                                 iterations: encryption.iterations)
            } catch {
                throw RestoreProblem.wrongRecoveryCode
            }
        } else {
            plain = payload
        }
        do {
            return try JSONDecoder().decode(BackupData.self, from: plain)
        } catch {
            throw RestoreProblem.damaged
        }
    }
}
