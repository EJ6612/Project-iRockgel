//
//  EnvelopeLog.swift
//  Project iRockgel
//

import Foundation
import CryptoKit

/// The log of team envelopes (docs/sync-protocol.md, "The log"; SRS R13.4):
/// those of the current epoch from the last 30 days that this phone made or
/// received, byte for byte. An envelope's id is SHA-256 of its bytes; a
/// phone applies each id once, however it came.
///
/// It's also the outbox: envelopes this phone made, or received over Wi-Fi,
/// that aren't on the group mailbox yet wait here for the next online sync.
/// Envelopes are already encrypted with the team's key, so they're kept as
/// they are. With `folder` the log is kept in files there; without, in memory.
final class EnvelopeLog {
    struct Entry: Codable, Equatable {
        /// SHA-256 of the body, base64url.
        var id: String
        var epoch: Int
        var at: Int64
        /// This phone made it.
        var mine = false
        /// It came over Wi-Fi and was applied here.
        var received = false
        /// It's on the group mailbox (sent or fetched).
        var onMailbox = false
    }

    /// How long envelopes are kept: 30 days.
    static let keepMillis: Int64 = 30 * 24 * 3_600_000

    private let folder: URL?
    private var entries: [Entry] = []
    private var memoryBodies: [String: Data] = [:]

    init(folder: URL? = nil) {
        self.folder = folder
        guard let folder else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: folder.appending(path: "log.json")),
           let loaded = try? JSONDecoder().decode([Entry].self, from: data) {
            // One whose body is missing (cut short while writing) is dropped.
            entries = loaded.filter { FileManager.default.fileExists(atPath: bodyURL($0.id).path) }
        }
    }

    static func id(of body: Data) -> String { GroupCrypto.b64(GroupCrypto.sha256(body)) }

    /// The short id sent in a Wi-Fi `have`: the first 16 bytes of the id, base64url.
    static func shortID(_ id: String) -> String {
        GroupCrypto.b64(((try? GroupCrypto.unb64(id)) ?? Data()).prefix(16))
    }

    func entry(_ id: String) -> Entry? { entries.first { $0.id == id } }

    /// Adds an envelope, or updates the flags of one already here.
    @discardableResult
    func add(_ body: Data, epoch: Int, at: Int64, mine: Bool = false, received: Bool = false,
             onMailbox: Bool = false) -> Entry {
        let id = Self.id(of: body)
        if let index = entries.firstIndex(where: { $0.id == id }) {
            var merged = entries[index]
            merged.mine = merged.mine || mine
            merged.received = merged.received || received
            merged.onMailbox = merged.onMailbox || onMailbox
            if merged != entries[index] {
                entries[index] = merged
                saveIndex()
            }
            return merged
        }
        let entry = Entry(id: id, epoch: epoch, at: at, mine: mine, received: received, onMailbox: onMailbox)
        writeBody(id, body)
        entries.append(entry)
        saveIndex()
        return entry
    }

    func markOnMailbox(_ id: String) {
        guard let index = entries.firstIndex(where: { $0.id == id }), !entries[index].onMailbox else { return }
        entries[index].onMailbox = true
        saveIndex()
    }

    func entries(epoch: Int) -> [Entry] { entries.filter { $0.epoch == epoch } }

    /// Envelopes of `epoch` not yet on the group mailbox; with `mineOnly`, only this phone's.
    func waiting(epoch: Int, mineOnly: Bool) -> [Entry] {
        entries.filter { $0.epoch == epoch && !$0.onMailbox && (!mineOnly || $0.mine) }
    }

    /// True if the body of envelope `id` is still stored.
    func hasBody(_ id: String) -> Bool {
        guard folder != nil else { return memoryBodies[id] != nil }
        return FileManager.default.fileExists(atPath: bodyURL(id).path)
    }

    func body(_ id: String) -> Data? {
        guard folder != nil else { return memoryBodies[id] }
        return try? Data(contentsOf: bodyURL(id))
    }

    /// Drops envelopes from before `since` and from any epoch but `epoch`.
    func prune(epoch: Int, since: Int64) {
        let drop = entries.filter { $0.epoch != epoch || $0.at < since }
        guard !drop.isEmpty else { return }
        entries.removeAll { $0.epoch != epoch || $0.at < since }
        saveIndex()
        drop.forEach { deleteBody($0.id) }
    }

    /// Forgets everything, e.g. when the team ends.
    func clear() {
        entries.forEach { deleteBody($0.id) }
        entries = []
        saveIndex()
    }

    private func bodyURL(_ id: String) -> URL {
        (folder ?? URL(fileURLWithPath: "/")).appending(path: "\(id).env")
    }

    private func writeBody(_ id: String, _ body: Data) {
        if folder == nil { memoryBodies[id] = body } else { try? body.write(to: bodyURL(id), options: .atomic) }
    }

    private func deleteBody(_ id: String) {
        if folder == nil { memoryBodies[id] = nil } else { try? FileManager.default.removeItem(at: bodyURL(id)) }
    }

    private func saveIndex() {
        guard let folder, let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: folder.appending(path: "log.json"), options: .atomic)
    }
}
