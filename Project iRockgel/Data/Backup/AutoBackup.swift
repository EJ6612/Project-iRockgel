//
//  AutoBackup.swift
//  Project iRockgel
//

import Foundation
import SwiftData

/// Automatic backups (SRS R10.6): once a day or once a week, writes a
/// backup into the folder the user chose, and deletes the oldest automatic
/// ones so only the newest `keepCount` stay.
///
/// iOS doesn't let an app run on a timer, so a backup is made when the app
/// opens or comes back to the front and one is due: on a later day than the
/// last one for daily backups, or 7 or more days later for weekly ones. The
/// folder can be in any app that offers one in Files, such as iCloud Drive,
/// which then uploads the file itself. This app only ever writes a file.
@MainActor
enum AutoBackup {
    /// How many automatic backups to keep in the folder (SRS R10.6c).
    static let keepCount = 5

    /// The frequency the user chose.
    static func frequency(_ defaults: UserDefaults = .standard) -> AutoBackupFrequency {
        defaults.string(forKey: BackupKeys.autoFrequency).flatMap(AutoBackupFrequency.init(rawValue:)) ?? .off
    }

    /// Remembers `folder`, a folder the user just picked, for later backups.
    ///
    /// - Returns: false if iOS wouldn't let the app keep access to it.
    static func setFolder(_ folder: URL, defaults: UserDefaults = .standard) -> Bool {
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        guard let bookmark = try? folder.bookmarkData() else { return false }
        defaults.set(bookmark, forKey: BackupKeys.autoFolderBookmark)
        defaults.set(folder.lastPathComponent, forKey: BackupKeys.autoFolderName)
        defaults.removeObject(forKey: BackupKeys.lastAutoBackupFailed)
        return true
    }

    static func hasFolder(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.data(forKey: BackupKeys.autoFolderBookmark) != nil
    }

    /// True if a backup is due at `now`.
    static func isDue(now: Date = Date(), defaults: UserDefaults = .standard) -> Bool {
        guard let days = frequency(defaults).days, hasFolder(defaults) else { return false }
        let last = defaults.double(forKey: BackupKeys.lastAutoBackupAt)
        guard last > 0 else { return true }
        let calendar = Calendar.current
        let lastDay = calendar.startOfDay(for: Date(timeIntervalSince1970: last))
        let today = calendar.startOfDay(for: now)
        let elapsed = calendar.dateComponents([.day], from: lastDay, to: today).day ?? 0
        return elapsed >= days
    }

    /// Makes a backup if one is due. Call when the app comes to the front.
    static func runIfDue(container: ModelContainer, now: Date = Date(), defaults: UserDefaults = .standard) {
        guard isDue(now: now, defaults: defaults) else { return }
        run(container: container, now: now, defaults: defaults)
    }

    /// Makes a backup now, recording whether it worked for the Backup &
    /// restore screen. A failure is tried again next time the app opens.
    static func run(container: ModelContainer, now: Date = Date(), defaults: UserDefaults = .standard) {
        do {
            try write(container: container, now: now, defaults: defaults)
            defaults.set(now.timeIntervalSince1970, forKey: BackupKeys.lastAutoBackupAt)
            defaults.set(false, forKey: BackupKeys.lastAutoBackupFailed)
        } catch {
            // e.g. the folder was deleted, or is in an app that was removed.
            defaults.set(true, forKey: BackupKeys.lastAutoBackupFailed)
        }
    }

    private struct NoFolder: Error {}

    private static func write(container: ModelContainer, now: Date, defaults: UserDefaults) throws {
        guard let bookmark = defaults.data(forKey: BackupKeys.autoFolderBookmark) else { throw NoFolder() }
        var stale = false
        let folder = try URL(resolvingBookmarkData: bookmark, bookmarkDataIsStale: &stale)
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        if stale, let fresh = try? folder.bookmarkData() {
            defaults.set(fresh, forKey: BackupKeys.autoFolderBookmark)
        }

        let backup = try BackupStore.makeBackup(from: container.mainContext, defaults: defaults)
        let file = folder.appendingPathComponent(fileName(for: now))
        do {
            try backup.write(to: file)
        } catch {
            // Don't leave a broken file, which would also count as a kept one.
            try? FileManager.default.removeItem(at: file)
            throw error
        }

        // Tidying up is best effort: the new backup is already saved.
        deleteOldBackups(in: folder)
    }

    /// Deletes all but the newest `keepCount` automatic backups in `folder`.
    /// Only files named like ours are touched; the time in the name sorts them.
    private static func deleteOldBackups(in folder: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names.filter(isAutoBackupName).sorted(by: >).dropFirst(keepCount) {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    /// e.g. "rockgel-auto-backup-20261206-153000.zip", in UTC so names sort
    /// by time, as on Android.
    static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return "rockgel-auto-backup-\(formatter.string(from: date)).zip"
    }

    /// True for names like "rockgel-auto-backup-20261206-153000.zip".
    static func isAutoBackupName(_ name: String) -> Bool {
        name.wholeMatch(of: #/rockgel-auto-backup-\d{8}-\d{6}\.zip/#) != nil
    }
}
