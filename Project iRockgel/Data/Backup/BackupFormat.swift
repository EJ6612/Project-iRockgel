//
//  BackupFormat.swift
//  Project iRockgel
//

import Foundation

// What a backup file holds (SRS R10.1), as described in the Android
// project's docs/backup-format.md. Keep the two in step: a backup made by
// either app must restore in the other with identical data (SRS R10.8).
//
// These types are separate from the SwiftData models, so the file stays the
// same when the models change. Dates and times are ISO-8601 text, e.g.
// "2027-04-17", "15:30" and "2027-04-17T15:30".
//
// Fields that may be missing are read with their default, as the Android
// app does, and unknown fields are ignored.

nonisolated enum BackupFormat {
    /// The only value allowed in the manifest's `format`.
    static let name = "rockgel-backup"

    /// The newest format version this app writes and reads (SRS R10.3).
    static let version = 1

    static let cipherAES256GCM = "AES-256-GCM"
    static let kdfPBKDF2 = "PBKDF2-HMAC-SHA256"
    /// No derivation: the key is the account's 32-byte backup key, for a
    /// cloud backup (SRS R11.7h).
    static let kdfAccountKey = "account-backup-key"
}

/// manifest.json: what the file is, and how its data is stored.
nonisolated struct BackupManifest: Codable, Equatable, Sendable {
    var format = BackupFormat.name
    var version = BackupFormat.version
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
        format = try container.decodeIfPresent(String.self, forKey: .format) ?? BackupFormat.name
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? BackupFormat.version
        createdAt = try container.decode(String.self, forKey: .createdAt)
        appVersion = try container.decode(String.self, forKey: .appVersion)
        encryption = try container.decodeIfPresent(BackupEncryption.self, forKey: .encryption)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(format, forKey: .format)
        try container.encode(version, forKey: .version)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(appVersion, forKey: .appVersion)
        // Written as null, as the Android app does.
        try container.encode(encryption, forKey: .encryption)
    }
}

/// How the data is encrypted: with a recovery code through PBKDF2, or for a
/// cloud backup with the account's backup key itself.
nonisolated struct BackupEncryption: Codable, Equatable, Sendable {
    var cipher = BackupFormat.cipherAES256GCM
    var kdf = BackupFormat.kdfPBKDF2
    var iterations = 0
    /// Base64 (standard alphabet, with padding); empty for the account key.
    var salt = ""

    var usesAccountKey: Bool {
        kdf == BackupFormat.kdfAccountKey
    }

    init(cipher: String = BackupFormat.cipherAES256GCM, kdf: String = BackupFormat.kdfPBKDF2, iterations: Int = 0, salt: String = "") {
        self.cipher = cipher
        self.kdf = kdf
        self.iterations = iterations
        self.salt = salt
    }

    private enum CodingKeys: String, CodingKey {
        case cipher, kdf, iterations, salt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cipher = try container.decodeIfPresent(String.self, forKey: .cipher) ?? BackupFormat.cipherAES256GCM
        kdf = try container.decodeIfPresent(String.self, forKey: .kdf) ?? BackupFormat.kdfPBKDF2
        iterations = try container.decodeIfPresent(Int.self, forKey: .iterations) ?? 0
        salt = try container.decodeIfPresent(String.self, forKey: .salt) ?? ""
    }
}

/// data.json: everything in the app.
nonisolated struct BackupData: Codable, Equatable, Sendable {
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
        // Android requires the profile; a backup without one is damaged.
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

/// The names and wedding date. `partnerOneName` is the name of the person
/// whose phone made the backup ("your name"), `partnerTwoName` their
/// partner's.
nonisolated struct BackupProfile: Codable, Equatable, Sendable {
    var partnerOneName = ""
    var partnerTwoName = ""
    var weddingDate: String?

    init(partnerOneName: String = "", partnerTwoName: String = "", weddingDate: String? = nil) {
        self.partnerOneName = partnerOneName
        self.partnerTwoName = partnerTwoName
        self.weddingDate = weddingDate
    }

    private enum CodingKeys: String, CodingKey {
        case partnerOneName, partnerTwoName, weddingDate
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        partnerOneName = try c.decodeIfPresent(String.self, forKey: .partnerOneName) ?? ""
        partnerTwoName = try c.decodeIfPresent(String.self, forKey: .partnerTwoName) ?? ""
        weddingDate = try c.decodeIfPresent(String.self, forKey: .weddingDate)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(partnerOneName, forKey: .partnerOneName)
        try c.encode(partnerTwoName, forKey: .partnerTwoName)
        try c.encode(weddingDate, forKey: .weddingDate)
    }
}

/// This phone's own settings, which aren't synced.
nonisolated struct BackupSettings: Codable, Equatable, Sendable {
    /// "Light", "Dark" or "System".
    var theme = "System"
    /// The wedding colour chosen as the accent colour (SRS S6.2), or nil.
    var accentColourId: String?

    init(theme: String = "System", accentColourId: String? = nil) {
        self.theme = theme
        self.accentColourId = accentColourId
    }

    private enum CodingKeys: String, CodingKey {
        case theme, accentColourId
    }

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

/// A wedding colour (SRS S6.1). `color` is "#RRGGBB"; colours are shown in
/// increasing `position`, ties by `id`.
nonisolated struct BackupWeddingColour: Codable, Equatable, Sendable {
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

    private enum CodingKeys: String, CodingKey {
        case id, color, name, position
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        color = try c.decode(String.self, forKey: .color)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        position = try c.decodeIfPresent(Int64.self, forKey: .position) ?? 0
    }
}

nonisolated struct BackupCategory: Codable, Equatable, Sendable {
    var id: String
    var name: String
    /// ARGB as a signed 32-bit number, e.g. -1544302 for 0xFFE86F92.
    var color: Int32
    var emoji: String
}

nonisolated struct BackupEvent: Codable, Equatable, Sendable {
    var id: String
    var title: String
    var start: String
    var end: String
    var categoryId = "other"
    var reminderMinutesBefore: Int?
    var customReminderAt: String?
    var location = ""
    var notes = ""

    init(
        id: String, title: String, start: String, end: String, categoryId: String,
        reminderMinutesBefore: Int?, customReminderAt: String?, location: String, notes: String
    ) {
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
        categoryId = try c.decodeIfPresent(String.self, forKey: .categoryId) ?? "other"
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

nonisolated struct BackupVendor: Codable, Equatable, Sendable {
    var id: String
    var name: String
    var emoji: String
    var phone = ""
    /// The phone number can receive text messages.
    var textable = false
    var email = ""
    var address = ""
    var notes = ""

    init(
        id: String, name: String, emoji: String, phone: String, textable: Bool,
        email: String, address: String, notes: String
    ) {
        self.id = id
        self.name = name
        self.emoji = emoji
        self.phone = phone
        self.textable = textable
        self.email = email
        self.address = address
        self.notes = notes
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, emoji, phone, textable, email, address, notes
    }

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

nonisolated struct BackupChecklist: Codable, Equatable, Sendable {
    var id: String
    var title: String
}

nonisolated struct BackupChecklistItem: Codable, Equatable, Sendable {
    var id: String
    var checklistId: String
    var title: String
    var checked = false
    var position = 0

    init(id: String, checklistId: String, title: String, checked: Bool, position: Int) {
        self.id = id
        self.checklistId = checklistId
        self.title = title
        self.checked = checked
        self.position = position
    }

    private enum CodingKeys: String, CodingKey {
        case id, checklistId, title, checked, position
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        checklistId = try c.decode(String.self, forKey: .checklistId)
        title = try c.decode(String.self, forKey: .title)
        checked = try c.decodeIfPresent(Bool.self, forKey: .checked) ?? false
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
    }
}

/// A checklist's date: at most one per checklist. `time` may be nil.
nonisolated struct BackupChecklistDate: Codable, Equatable, Sendable {
    var checklistId: String
    var date: String
    var time: String?
    var remind = false

    init(checklistId: String, date: String, time: String?, remind: Bool) {
        self.checklistId = checklistId
        self.date = date
        self.time = time
        self.remind = remind
    }

    private enum CodingKeys: String, CodingKey {
        case checklistId, date, time, remind
    }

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

nonisolated struct BackupEventVendorLink: Codable, Equatable, Hashable, Sendable {
    var eventId: String
    var vendorId: String
}

nonisolated struct BackupEventChecklistLink: Codable, Equatable, Hashable, Sendable {
    var eventId: String
    var checklistId: String
}

nonisolated struct BackupVendorChecklistLink: Codable, Equatable, Hashable, Sendable {
    var vendorId: String
    var checklistId: String
}

// MARK: - Values as the file writes them

/// Conversions between the app's values and the file's text, shared by
/// backups and, later, sync.
nonisolated enum BackupValues {
    /// IDs as Android writes them: lower-case UUIDs.
    static func text(for id: UUID) -> String {
        id.uuidString.lowercased()
    }

    /// The UUID for an ID in a file. Both apps make UUIDs, but the format
    /// allows any text, so anything else is turned into a fixed UUID made
    /// from it: the same text always gives the same UUID, so links between
    /// rows still line up.
    static func uuid(for text: String) -> UUID {
        if let uuid = UUID(uuidString: text) {
            return uuid
        }
        return NameBasedUUID.make(from: text)
    }

    /// A category colour as the file writes it: ARGB as a signed 32-bit
    /// number.
    static func signedARGB(_ argb: Int) -> Int32 {
        Int32(truncatingIfNeeded: argb)
    }

    /// A category colour from the file, as the app keeps it (0xFF9E9E9E).
    static func argb(fromSigned value: Int32) -> Int {
        Int(UInt32(bitPattern: value))
    }

    /// "15:30" (or "15:30:45") as minutes after midnight, or nil if it
    /// isn't a time.
    static func minutes(fromTime text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              parts[0].count == 2, parts[1].count == 2,
              let hour = Int(parts[0]), (0..<24).contains(hour),
              let minute = Int(parts[1]), (0..<60).contains(minute)
        else { return nil }
        if parts.count == 3 {
            // Seconds, possibly with a fraction ("45" or "45.5").
            let seconds = parts[2].split(separator: ".", omittingEmptySubsequences: false)
            guard let whole = seconds.first, whole.count == 2,
                  let second = Int(whole), (0..<60).contains(second),
                  seconds.count <= 2,
                  seconds.count == 1 || seconds[1].allSatisfy(\.isNumber)
            else { return nil }
        }
        return hour * 60 + minute
    }

    /// Minutes after midnight as "15:30".
    static func timeText(minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    /// A wedding colour's "#RRGGBB" (or "RRGGBB", or the short "#RGB"), in
    /// any case, as an opaque ARGB number; nil if it isn't a colour. The
    /// same rules as Android's `ColourHex.parse`.
    static func argb(fromHex text: String) -> Int? {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") {
            digits.removeFirst()
        }
        if digits.count == 3 {
            digits = digits.map { "\($0)\($0)" }.joined()
        }
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit),
              let rgb = Int(digits, radix: 16)
        else { return nil }
        return 0xFF00_0000 | rgb
    }

    /// An ARGB colour as "#RRGGBB", upper case as on Android.
    static func hex(fromARGB argb: Int) -> String {
        String(format: "#%06X", argb & 0xFF_FFFF)
    }

    /// When a backup was made, e.g. "2026-12-06T15:30:00Z".
    static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    /// A timestamp from a manifest, or nil if it can't be read.
    static func date(fromTimestamp text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: text) {
            return date
        }
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text)
    }
}
