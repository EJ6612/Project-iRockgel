//
//  EnvelopeLog.swift
//  Project iRockgel
//

import Foundation

/// The log of group envelopes ("The log", SRS R13.4): those of the current
/// epoch from the last 30 days that this phone made or received, from the
/// group mailbox or over Wi-Fi, byte for byte. An envelope's id is SHA-256 of
/// its bytes; a phone applies each id once, whichever way it came.
///
/// It is also the outbox: envelopes this phone made, or received over Wi-Fi,
/// that aren't on the group mailbox yet wait here for the next online sync
/// ("A sync", steps 1 and 5).
///
/// Envelopes are already encrypted with the group's key, so they are kept as
/// they are. With `directory` the log is kept in files there; without, in
/// memory. Safe to use from several threads.
nonisolated final class EnvelopeLog: @unchecked Sendable {
    /// One envelope.
    struct Entry: Codable, Equatable, Sendable {
        /// SHA-256 of the body, base64url.
        var id: String
        var epoch: Int
        /// Milliseconds since 1970.
        var at: Int64
        /// This phone made it.
        var mine = false
        /// It came over Wi-Fi and was applied here.
        var received = false
        /// It is on the group mailbox (sent or fetched).
        var onMailbox = false

        init(id: String, epoch: Int, at: Int64, mine: Bool = false, received: Bool = false, onMailbox: Bool = false) {
            self.id = id
            self.epoch = epoch
            self.at = at
            self.mine = mine
            self.received = received
            self.onMailbox = onMailbox
        }

        private enum CodingKeys: String, CodingKey { case id, epoch, at, mine, received, onMailbox }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            epoch = try c.decode(Int.self, forKey: .epoch)
            at = try c.decode(Int64.self, forKey: .at)
            mine = try c.decodeIfPresent(Bool.self, forKey: .mine) ?? false
            received = try c.decodeIfPresent(Bool.self, forKey: .received) ?? false
            onMailbox = try c.decodeIfPresent(Bool.self, forKey: .onMailbox) ?? false
        }
    }

    /// How long envelopes are kept: 30 days, in milliseconds.
    static let keepMillis: Int64 = 30 * 24 * 3_600_000
    private static let index = "log.json"

    private let directory: URL?
    private let lock = NSLock()
    private var all: [Entry] = []
    private var memoryBodies: [String: Data] = [:]

    init(directory: URL? = nil) {
        self.directory = directory
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: directory.appendingPathComponent(Self.index)),
           let loaded = try? JSONDecoder().decode([Entry].self, from: data) {
            // An entry whose body is missing (cut short while writing) is dropped.
            all = loaded.filter { FileManager.default.fileExists(atPath: bodyURL($0.id).path) }
        }
    }

    func entry(_ id: String) -> Entry? {
        lock.withLock { all.first { $0.id == id } }
    }

    /// Adds an envelope of `epoch`, or updates the flags of one already here.
    ///
    /// - Returns: the entry as it now is.
    @discardableResult
    func add(
        _ body: Data, epoch: Int, at: Int64, mine: Bool = false, received: Bool = false, onMailbox: Bool = false
    ) throws -> Entry {
        try lock.withLock {
            let id = Self.idOf(body)
            if let i = all.firstIndex(where: { $0.id == id }) {
                var merged = all[i]
                merged.mine = merged.mine || mine
                merged.received = merged.received || received
                merged.onMailbox = merged.onMailbox || onMailbox
                if merged != all[i] {
                    all[i] = merged
                    try saveIndex()
                }
                return merged
            }
            let entry = Entry(id: id, epoch: epoch, at: at, mine: mine, received: received, onMailbox: onMailbox)
            try writeBody(id, body)
            all.append(entry)
            try saveIndex()
            return entry
        }
    }

    func markOnMailbox(_ id: String) throws {
        try lock.withLock {
            guard let i = all.firstIndex(where: { $0.id == id }), !all[i].onMailbox else { return }
            all[i].onMailbox = true
            try saveIndex()
        }
    }

    /// The envelopes of `epoch`, in the order they were added.
    func entries(epoch: Int) -> [Entry] {
        lock.withLock { all.filter { $0.epoch == epoch } }
    }

    /// Envelopes of `epoch` not yet on the group mailbox; with `mineOnly`, only this phone's.
    func waiting(epoch: Int, mineOnly: Bool) -> [Entry] {
        lock.withLock { all.filter { $0.epoch == epoch && !$0.onMailbox && (!mineOnly || $0.mine) } }
    }

    func body(_ id: String) -> Data? {
        lock.withLock {
            if directory == nil { return memoryBodies[id] }
            return try? Data(contentsOf: bodyURL(id))
        }
    }

    /// Drops envelopes from before `since` and from any epoch but `epoch`.
    func prune(epoch: Int, since: Int64) {
        lock.withLock {
            let drop = all.filter { $0.epoch != epoch || $0.at < since }
            guard !drop.isEmpty else { return }
            all.removeAll { $0.epoch != epoch || $0.at < since }
            try? saveIndex()
            drop.forEach { deleteBody($0.id) }
        }
    }

    /// Forgets everything, e.g. when the team ends.
    func clear() {
        lock.withLock {
            all.forEach { deleteBody($0.id) }
            all = []
            try? saveIndex()
        }
    }

    private func writeBody(_ id: String, _ body: Data) throws {
        if directory == nil {
            memoryBodies[id] = body
        } else {
            try body.write(to: bodyURL(id), options: .atomic)
        }
    }

    private func deleteBody(_ id: String) {
        if directory == nil {
            memoryBodies[id] = nil
        } else {
            try? FileManager.default.removeItem(at: bodyURL(id))
        }
    }

    private func saveIndex() throws {
        guard let directory else { return }
        try JSONEncoder().encode(all).write(to: directory.appendingPathComponent(Self.index), options: .atomic)
    }

    private func bodyURL(_ id: String) -> URL {
        directory!.appendingPathComponent("\(id).env")
    }

    /// An envelope's id, SHA-256 of its bytes, base64url.
    static func idOf(_ body: Data) -> String {
        GroupCrypto.b64(GroupCrypto.sha256(body))
    }

    /// The short id sent in `have`: the first 16 bytes of the id, base64url.
    static func shortID(_ id: String) -> String {
        GroupCrypto.b64((try? GroupCrypto.unb64(id))?.prefix(16) ?? Data())
    }
}
