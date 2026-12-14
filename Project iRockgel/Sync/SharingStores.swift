//
//  SharingStores.swift
//  Project iRockgel
//

import Foundation

/// Saves the account, the team and a join in progress in the Keychain:
/// they hold private keys and secrets, which never leave this phone.
nonisolated enum SharingStore {
    private static let accountKey = "sharing_account"
    private static let groupKey = "sharing_group"
    private static let pendingJoinKey = "sharing_pending_join"

    static func loadAccount() -> AccountState? { load(AccountState.self, accountKey) }
    static func saveAccount(_ account: AccountState?) { save(account, accountKey) }

    static func loadGroup() -> GroupState? { load(GroupState.self, groupKey) }
    static func saveGroup(_ group: GroupState?) { save(group, groupKey) }

    static func loadPendingJoin() -> PendingJoin? { load(PendingJoin.self, pendingJoinKey) }
    static func savePendingJoin(_ pending: PendingJoin?) { save(pending, pendingJoinKey) }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = KeychainStore.data(for: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func save<T: Encodable>(_ value: T?, _ key: String) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            KeychainStore.remove(key)
            return
        }
        KeychainStore.set(data, for: key)
    }
}

/// A step failed for a reason to tell the user in these words.
nonisolated struct SharingProblem: Error {
    let message: String

    init(_ message: String) {
        self.message = message
    }
}

/// The server's name as people know it, e.g. "rockgel.ej6612.dev".
func serverName(_ server: String?) -> String {
    server.map(serverHost) ?? "another server"
}

/// True for an error that means the server couldn't be reached at all.
nonisolated func isConnectionProblem(_ error: Error) -> Bool {
    error is URLError
}

/// True for a connection refused because the server's certificate isn't trusted.
nonisolated func isCertificateProblem(_ error: Error) -> Bool {
    guard let error = error as? URLError else { return false }
    switch error.code {
    case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
         .serverCertificateHasUnknownRoot, .secureConnectionFailed, .clientCertificateRejected:
        return true
    default:
        return false
    }
}
