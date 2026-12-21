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
/// account's device list, and as a member of a team, and stamps its changes.
///
/// The Keychain keeps the account and the team when the app is deleted, but
/// UserDefaults go. So the id is kept in the Keychain too, and `settle()`
/// puts it back in UserDefaults when the app starts: a reinstalled phone
/// must stamp its changes with the id its account and team know it by, or
/// the team drops them as not its own.
enum DeviceIdentity {
    private static let key = "sync_device_id"
    private static let service = "dev.ej6612.rockgel.device"

    /// 16 random bytes, base64url, as the server expects.
    static func id(_ defaults: UserDefaults = .standard) -> String {
        if let id = defaults.string(forKey: key), isValid(id) {
            return id
        }
        let id = GroupCrypto.b64(GroupCrypto.randomBytes(16))
        defaults.set(id, forKey: key)
        return id
    }

    /// Run once as the app starts, before anything is stamped.
    static func settle(_ defaults: UserDefaults = .standard) {
        let kept = readKeychain()
        let id = choose(kept: kept, account: AccountStore.read()?.deviceID, team: GroupStore.group()?.deviceId,
                        saved: defaults.string(forKey: key))
        if kept != id { writeKeychain(id) }
        if defaults.string(forKey: key) != id { defaults.set(id, forKey: key) }
    }

    /// The id to use: the Keychain's, else the one the signed-in account or
    /// the team knows (kept by a version that didn't keep the id), else the
    /// one in UserDefaults, else a new one.
    static func choose(kept: String?, account: String?, team: String?, saved: String?) -> String {
        [kept, account, team, saved].compactMap { $0 }.first(where: isValid)
            ?? GroupCrypto.b64(GroupCrypto.randomBytes(16))
    }

    nonisolated private static func isValid(_ id: String) -> Bool {
        (try? GroupCrypto.unb64(id, length: 16)) != nil
    }

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "id"
        ]
    }

    private static func readKeychain() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func writeKeychain(_ id: String) {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(id.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}
