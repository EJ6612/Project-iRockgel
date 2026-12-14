//
//  KeychainStore.swift
//  Project iRockgel
//

import Foundation
import Security

/// Small secrets kept in the iOS Keychain, such as the backup recovery code
/// (SRS R10.5) and, for sharing, the device's and account's keys.
///
/// Items are readable after the phone is first unlocked, so automatic
/// backups and background sync can use them, and never leave this phone:
/// they aren't in iCloud Keychain or in device backups.
nonisolated enum KeychainStore {
    private static let service = "dev.ej6612.rockgel"

    static func data(for key: String) -> Data? {
        var query = baseQuery(for: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    static func string(for key: String) -> String? {
        data(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Saves `value` under `key`, replacing what was there.
    @discardableResult
    static func set(_ value: Data, for key: String) -> Bool {
        let query = baseQuery(for: key)
        let attributes: [String: Any] = [
            kSecValueData as String: value,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecSuccess {
            return true
        }
        guard status == errSecItemNotFound else { return false }
        var item = query
        item.merge(attributes) { _, new in new }
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    @discardableResult
    static func set(_ value: String, for key: String) -> Bool {
        set(Data(value.utf8), for: key)
    }

    static func remove(_ key: String) {
        SecItemDelete(baseQuery(for: key) as CFDictionary)
    }

    private static func baseQuery(for key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
    }
}

/// This phone's backup recovery code (SRS R10.5a), so automatic backups
/// can be encrypted without asking, and the user can see the code again on
/// the Backup & Restore screen.
nonisolated enum RecoveryCodeStore {
    private static let key = "backup_recovery_code"

    /// The saved code, making and saving a new one the first time.
    static func getOrCreate() -> String {
        if let code = read() {
            return code
        }
        let code = RecoveryCode.generate()
        save(code)
        return code
    }

    /// The saved code, or nil if there is none.
    static func read() -> String? {
        KeychainStore.string(for: key).map(RecoveryCode.normalize)
    }

    /// Saves `code` as this phone's recovery code (SRS R10.5c).
    static func save(_ code: String) {
        KeychainStore.set(RecoveryCode.normalize(code), for: key)
    }
}
