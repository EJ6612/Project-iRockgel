//
//  CloudBackup.swift
//  Project iRockgel
//

import Foundation
import SwiftData

extension StorageKeys {
    /// Cloud backup to the account's server (SRS R11.7a): off until the user agrees.
    static let cloudBackupOn = "cloud_backup_on"
    static let cloudBackupFrequency = "cloud_backup_frequency"
    /// When the last cloud backup finished, ISO-8601 in UTC.
    static let lastCloudBackup = "last_cloud_backup"
    /// True if the most recent cloud backup failed.
    static let lastCloudBackupFailed = "last_cloud_backup_failed"
}

/// A cloud backup step failed; `message` says why, for the user.
nonisolated struct CloudBackupError: Error {
    let message: String
}

/// Cloud backups (SRS R11.7): backups of the whole app kept on the server of
/// the signed-in account, so a new phone can get the plan back by signing
/// in and restoring one.
///
/// The plan never reaches the server readably. Each backup is the usual
/// backup file, encrypted on this phone with the account's backup key from
/// its keyring, which the server never has (SRS R11.7h). The server keeps
/// the account's newest three (SRS R11.9a).
///
/// iOS doesn't run apps on a timer, so a backup that is due is made when the
/// app opens, and in the background when iOS gives the app time.
@MainActor
enum CloudBackup {
    private static var defaults: UserDefaults { .standard }
    private static var accounts: AccountManager { .shared }

    static var isOn: Bool {
        defaults.bool(forKey: StorageKeys.cloudBackupOn)
    }

    static var frequency: AutoBackupFrequency {
        defaults.string(forKey: StorageKeys.cloudBackupFrequency).flatMap(AutoBackupFrequency.init(rawValue:)) ?? .daily
    }

    static var lastBackup: Date? {
        defaults.string(forKey: StorageKeys.lastCloudBackup).flatMap(BackupValues.date(fromTimestamp:))
    }

    static var lastFailed: Bool {
        defaults.bool(forKey: StorageKeys.lastCloudBackupFailed)
    }

    /// Turns cloud backup on, after the user agreed to the consent screen,
    /// or off. Off stops new cloud backups; the ones on the server stay until deleted.
    static func setOn(_ on: Bool) {
        defaults.set(on, forKey: StorageKeys.cloudBackupOn)
        BackgroundWork.scheduleNext()
    }

    static func setFrequency(_ frequency: AutoBackupFrequency) {
        defaults.set(frequency.rawValue, forKey: StorageKeys.cloudBackupFrequency)
        BackgroundWork.scheduleNext()
    }

    /// Signed out: cloud backup needs the account (SRS R11.7a), so it stops with it.
    static func turnOff() {
        defaults.set(false, forKey: StorageKeys.cloudBackupOn)
        defaults.removeObject(forKey: StorageKeys.lastCloudBackup)
        defaults.removeObject(forKey: StorageKeys.lastCloudBackupFailed)
        BackgroundWork.scheduleNext()
    }

    /// When the next automatic cloud backup is due, or nil if none is.
    static func nextDue() -> Date? {
        guard isOn, accounts.account != nil, let interval = frequency.interval else { return nil }
        return lastBackup.map { $0.addingTimeInterval(interval) } ?? .now
    }

    /// True when an automatic cloud backup is due. A little early is fine,
    /// so a daily backup at about the same time each day isn't pushed later and later.
    static func isDue(now: Date = .now) -> Bool {
        guard let next = nextDue() else { return false }
        return now >= next.addingTimeInterval(-60 * 60)
    }

    /// Makes a cloud backup if one is due. A failure is shown on the Backup
    /// & Restore screen, and the next run tries again.
    static func runIfDue(in context: ModelContext) async {
        guard isDue() else { return }
        _ = try? await backUpNow(from: context)
    }

    /// Backs up everything to the account's server now, and records the result.
    ///
    /// - Throws: `CloudBackupError` with a message for the user.
    @discardableResult
    static func backUpNow(from context: ModelContext) async throws -> CloudAPI.BackupInfo {
        let account = try signedIn()
        do {
            let key = try account.backupKey
            let data = BackupContents.collect(from: context)
            let version = AppInfo.version
            let file = try await Task.detached(priority: .utility) {
                try BackupArchive.write(data, encryption: .accountKey(key), appVersion: version)
            }.value
            if file.count > CloudAPI.maxBackupBytes {
                throw CloudBackupError(message: "Your plan is too large for a cloud backup. Back up to a file instead.")
            }
            let info = try await call(account) {
                try await $0.uploadBackup(key: try account.key, file: file, formatVersion: BackupFormat.version)
            }
            defaults.set(BackupValues.timestamp(.now), forKey: StorageKeys.lastCloudBackup)
            defaults.set(false, forKey: StorageKeys.lastCloudBackupFailed)
            BackgroundWork.scheduleNext()
            return info
        } catch {
            defaults.set(true, forKey: StorageKeys.lastCloudBackupFailed)
            throw error as? CloudBackupError ?? CloudBackupError(message: "Couldn't make the cloud backup. Try again later.")
        }
    }

    /// The account's cloud backups, newest first.
    static func list() async throws -> [CloudAPI.BackupInfo] {
        let account = try signedIn()
        return try await call(account) { try await $0.listBackups(key: try account.key) }
    }

    /// Downloads one backup, to restore like a file (SRS R11.7c), with the
    /// account's backup key.
    static func download(_ id: String) async throws -> (file: Data, key: Data) {
        let account = try signedIn()
        let file = try await call(account) { try await $0.downloadBackup(key: try account.key, id: id) }
        return (file, try account.backupKey)
    }

    /// Deletes all of the account's cloud backups (SRS R11.7d).
    static func deleteAll() async throws {
        let account = try signedIn()
        try await call(account) { try await $0.deleteAllBackups(key: try account.key) }
    }

    /// The signed-in account's backup key, which opens its cloud backups; nil if signed out.
    static var accountBackupKey: Data? {
        try? accounts.account?.backupKey
    }

    private static func signedIn() throws -> AccountState {
        guard let account = accounts.account else {
            throw CloudBackupError(message: "Sign in to your account to use cloud backups.")
        }
        return account
    }

    /// Runs one server call, turning its errors into messages for the user.
    private static func call<T>(_ account: AccountState, _ body: (CloudAPI) async throws -> T) async throws -> T {
        let host = serverHost(account.server)
        do {
            return try await body(CloudAPI(account.server))
        } catch let error as ServerError {
            if error.isUnauthorized {
                accounts.onSignedOutElsewhere()
                throw CloudBackupError(message: "This phone was signed out of your account. Sign in again to use cloud backups.")
            }
            if error.isTooManyRequests { throw CloudBackupError(message: "Too many tries. Wait a minute, then try again.") }
            switch error.status {
            case 404: throw CloudBackupError(message: "That backup is no longer on the server.")
            case 413: throw CloudBackupError(message: "Your plan is too large for a cloud backup. Back up to a file instead.")
            case 507: throw CloudBackupError(message: "The server is full right now. Try again later.")
            default: throw CloudBackupError(message: "The server couldn't do that (\(error.status)). Try again later.")
            }
        } catch is URLError {
            throw CloudBackupError(message: "Couldn't reach \(host). Check your connection and try again.")
        } catch let error as CloudBackupError {
            throw error
        } catch {
            throw CloudBackupError(message: "\(host) gave an answer this app couldn't read. Try again later.")
        }
    }
}
