//
//  AccountStore.swift
//  Project iRockgel
//

import Foundation
import Security

/// Keeps this phone's account in the Keychain (SRS R12, R14.3): readable
/// once the phone has been unlocked, and never copied to another device or
/// into an iCloud or iTunes backup.
enum AccountStore {
    private static let service = "dev.ej6612.rockgel.account"
    private static let account = "account"

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    /// The saved account, or nil if this phone isn't signed in.
    static func read() -> AccountState? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return try? JSONDecoder().decode(AccountState.self, from: data)
    }

    @discardableResult
    static func save(_ state: AccountState) -> Bool {
        guard let data = try? JSONEncoder().encode(state) else { return false }
        SecItemDelete(baseQuery as CFDictionary)
        var item = baseQuery
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func clear() {
        SecItemDelete(baseQuery as CFDictionary)
    }
}

/// This phone's id, made once: it names the phone on the server, in its
/// account's device list, and as a member of a team.
enum DeviceIdentity {
    private static let key = "sync_device_id"

    /// 16 random bytes, base64url, as the server expects.
    static func id(_ defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: key), (try? GroupCrypto.unb64(id, length: 16)) != nil {
            return id
        }
        let id = GroupCrypto.b64(GroupCrypto.randomBytes(16))
        defaults.set(id, forKey: key)
        return id
    }
}
