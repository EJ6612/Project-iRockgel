//
//  BackupService.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// How often automatic backups are made (SRS R10.6b). Raw values as on
/// Android.
enum AutoBackupFrequency: String, CaseIterable, Identifiable {
    case off = "Off"
    case daily = "Daily"
    case weekly = "Weekly"

    var id: Self { self }

    var label: String {
        switch self {
        case .off: "Off"
        case .daily: "Every Day"
        case .weekly: "Every Week"
        }
    }

    /// The time between backups, or nil when off.
    var interval: TimeInterval? {
        switch self {
        case .off: nil
        case .daily: 24 * 60 * 60
        case .weekly: 7 * 24 * 60 * 60
        }
    }
}

extension StorageKeys {
    /// False only once the user deliberately turned encryption off
    /// (SRS R10.5b).
    static let backupEncrypt = "backup_encrypt"
    static let autoBackupFrequency = "auto_backup_frequency"
    /// A security-scoped bookmark to the folder for automatic backups.
    static let autoBackupFolder = "auto_backup_folder_bookmark"
    /// When the last automatic backup was made, ISO-8601 in UTC.
    static let lastAutoBackup = "last_auto_backup"
    /// True if the last automatic backup failed.
    static let lastAutoBackupFailed = "last_auto_backup_failed"
}

/// Makes and opens backup files (SRS R10). Files only go where the user
/// sends them: a place they pick, or the folder they chose for automatic
/// backups.
enum BackupService {
    /// Automatic backups kept in the folder (SRS R10.6c).
    nonisolated static let autoBackupKeepCount = 5

    /// True unless the user turned encryption off (SRS R10.5b).
    static var encryptsBackups: Bool {
        UserDefaults.standard.object(forKey: StorageKeys.backupEncrypt) as? Bool ?? true
    }

    /// A suggested name for a backup the user saves, e.g.
    /// "rockgel-backup-2026-12-06.zip".
    static func fileName(for date: Date = .now) -> String {
        "rockgel-backup-\(DayText.text(from: date)).zip"
    }

    /// The name of an automatic backup, in UTC so names sort by time, e.g.
    /// "rockgel-auto-backup-20261206-153000.zip".
    nonisolated static func autoBackupFileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "rockgel-auto-backup-\(formatter.string(from: date)).zip"
    }

    /// True for a name `autoBackupFileName` makes.
    nonisolated static func isAutoBackupFileName(_ name: String) -> Bool {
        name.wholeMatch(of: #/rockgel-auto-backup-\d{8}-\d{6}\.zip/#) != nil
    }

    /// A backup of everything, encrypted with this phone's recovery code
    /// unless the user turned encryption off.
    static func makeBackup(from context: ModelContext) async throws -> Data {
        let data = BackupContents.collect(from: context)
        let code = encryptsBackups ? RecoveryCodeStore.getOrCreate() : nil
        let version = AppInfo.version
        // PBKDF2 takes a moment: done away from the main thread.
        return try await Task.detached(priority: .userInitiated) {
            try BackupArchive.write(
                data,
                encryption: code.map { BackupArchive.Encryption.recoveryCode($0) } ?? .unencrypted,
                appVersion: version
            )
        }.value
    }

    /// Reads a backup file, without changing anything.
    static func open(_ file: Data) async throws -> OpenedBackup {
        try await Task.detached(priority: .userInitiated) {
            try BackupArchive.read(file)
        }.value
    }

    /// Reads an opened backup's data, trying this phone's own recovery code
    /// when the user didn't type one: most backups are restored on the
    /// phone that made them.
    ///
    /// A typed code that works becomes this phone's code (SRS R10.5c).
    ///
    /// - Parameter accountKey: the signed-in account's backup key, for a
    ///   cloud backup.
    /// - Throws: `RestoreProblem.wrongRecoveryCode` when a code is needed.
    static func decode(_ backup: OpenedBackup, typedCode: String?, accountKey: Data? = nil) async throws -> BackupData {
        let code = typedCode ?? RecoveryCodeStore.read()
        let data = try await Task.detached(priority: .userInitiated) {
            try backup.decode(recoveryCode: code, accountKey: accountKey)
        }.value
        if let typedCode, backup.isEncrypted, !backup.needsAccountKey {
            RecoveryCodeStore.save(typedCode)
        }
        return data
    }
}

// MARK: - Automatic backups

/// Automatic backups (SRS R10.6): every day or week, a backup is written
/// into the folder the user chose, and the oldest automatic ones are
/// deleted so only the newest five stay.
///
/// iOS doesn't run apps on a timer, so a backup that is due is made when
/// the app opens or comes back to the front, and in the background when
/// iOS gives the app time (see `BackgroundWork`).
enum AutoBackup {
    /// What the Backup & Restore screen says about the last automatic
    /// backup.
    static var lastBackup: Date? {
        UserDefaults.standard.string(forKey: StorageKeys.lastAutoBackup).flatMap(BackupValues.date(fromTimestamp:))
    }

    static var lastFailed: Bool {
        UserDefaults.standard.bool(forKey: StorageKeys.lastAutoBackupFailed)
    }

    static var frequency: AutoBackupFrequency {
        UserDefaults.standard.string(forKey: StorageKeys.autoBackupFrequency)
            .flatMap(AutoBackupFrequency.init(rawValue:)) ?? .off
    }

    /// The chosen folder, or nil. Reading the bookmark refreshes it if iOS
    /// says it is out of date.
    static func folderURL() -> URL? {
        guard let bookmark = UserDefaults.standard.data(forKey: StorageKeys.autoBackupFolder) else { return nil }
        var isStale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &isStale) else { return nil }
        if isStale {
            saveFolder(url)
        }
        return url
    }

    /// Remembers the folder the user picked (SRS R10.6a).
    @discardableResult
    static func saveFolder(_ url: URL) -> Bool {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let bookmark = try? url.bookmarkData() else { return false }
        UserDefaults.standard.set(bookmark, forKey: StorageKeys.autoBackupFolder)
        UserDefaults.standard.set(false, forKey: StorageKeys.lastAutoBackupFailed)
        return true
    }

    /// True when a backup is due: turned on, with a folder, and the last
    /// one older than the chosen interval.
    static func isDue(now: Date = .now) -> Bool {
        guard let interval = frequency.interval,
              UserDefaults.standard.data(forKey: StorageKeys.autoBackupFolder) != nil
        else { return false }
        guard let last = lastBackup else { return true }
        // A little early is fine, so a daily backup at about the same time
        // each day isn't pushed later and later.
        return now.timeIntervalSince(last) >= interval - 60 * 60
    }

    /// Makes a backup if one is due.
    static func runIfDue(in context: ModelContext) async {
        guard isDue() else { return }
        await run(in: context)
    }

    /// Writes a backup into the folder now, then deletes all but the newest
    /// five automatic ones. A failure is shown on the Backup & Restore
    /// screen, and the next run tries again.
    static func run(in context: ModelContext) async {
        guard let folder = folderURL() else { return }
        let now = Date.now
        do {
            let file = try await BackupService.makeBackup(from: context)
            try await Task.detached(priority: .utility) {
                try write(file, named: BackupService.autoBackupFileName(for: now), into: folder)
            }.value
            UserDefaults.standard.set(BackupValues.timestamp(now), forKey: StorageKeys.lastAutoBackup)
            UserDefaults.standard.set(false, forKey: StorageKeys.lastAutoBackupFailed)
        } catch {
            // e.g. the folder was deleted, or access to it was taken away.
            UserDefaults.standard.set(true, forKey: StorageKeys.lastAutoBackupFailed)
        }
    }

    /// Writes the file through file coordination, as the Files app expects
    /// for folders that may belong to iCloud Drive or another app, then
    /// tidies up.
    private nonisolated static func write(_ file: Data, named name: String, into folder: URL) throws {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                folder.stopAccessingSecurityScopedResource()
            }
        }

        let target = folder.appendingPathComponent(name, isDirectory: false)
        var coordinationError: NSError?
        var writeError: Error?
        NSFileCoordinator().coordinate(writingItemAt: target, options: .forReplacing, error: &coordinationError) { url in
            do {
                try file.write(to: url, options: .atomic)
            } catch {
                writeError = error
            }
        }
        if let error = coordinationError ?? writeError {
            throw error
        }

        // Tidying up is best effort: the new backup is already saved.
        deleteOldBackups(in: folder)
    }

    /// Deletes all but the newest five automatic backups. Only files named
    /// like ours are touched; the time in the name sorts them.
    private nonisolated static func deleteOldBackups(in folder: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        let ours = names.filter(BackupService.isAutoBackupFileName).sorted(by: >)
        for name in ours.dropFirst(BackupService.autoBackupKeepCount) {
            let url = folder.appendingPathComponent(name, isDirectory: false)
            NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: nil) { url in
                try? FileManager.default.removeItem(at: url)
            }
        }
    }
}
