//
//  TeamWifiSync.swift
//  Project iRockgel
//

import Foundation
import Network
import Observation

/// What a team Wi-Fi sync is doing, for the Wedding team screen.
enum TeamWifiStatus: Equatable {
    case idle
    /// Looking for the team's phones on this Wi-Fi until `endsAt`; `synced`
    /// are the names done so far. `offline`: started by Sync Now, because
    /// the server couldn't be reached.
    case searching(endsAt: Date, synced: [String], applied: Int, offline: Bool)
    /// Finished. `updateNeeded`: a member's phone speaks a newer Wi-Fi sync.
    /// `movedEpoch`: this phone got a new group secret it had missed (SRS R13.5c).
    case done(synced: [String], applied: Int, updateNeeded: Bool, movedEpoch: Bool, offline: Bool)
    case failed(String)
}

/// Wi-Fi sync with the phones of the wedding team (docs/sync-protocol.md,
/// "Wi-Fi sync", SRS R13), with no pairing: every member's phone already
/// has the team's keys. For a server-first team it is the way to sync where
/// the server can't be reached, such as a venue with no signal (SRS R13.3b).
///
/// A run announces this phone and looks for the others for up to 60
/// seconds, only after the user asked for it (SRS R13.3a), and syncs once
/// with each member it finds that is also syncing (SRS R13.3c). It ends
/// early once it has synced with every other device in the roster.
@Observable
@MainActor
final class TeamWifiSync {
    /// How long a run looks for the team's phones (SRS R13.3a).
    static let searchSeconds: TimeInterval = 60
    fileprivate static let maxConnections = 8 // SRS R13.3c
    fileprivate static let retrySeconds: TimeInterval = 2
    fileprivate static let yieldSeconds: TimeInterval = 3

    private(set) var status: TeamWifiStatus = .idle
    @ObservationIgnored private var run: Task<Void, Never>?

    var isRunning: Bool { run != nil }

    /// Starts a run, unless one is under way. `onFinished` is called after
    /// it, with what it did.
    func start(
        client: GroupClient, plan: PlanData, offline: Bool, onFinished: @escaping (TeamWifiStatus) async -> Void
    ) {
        guard run == nil else { return }
        run = Task {
            let result = await runOnce(client: client, plan: plan, offline: offline)
            guard !Task.isCancelled else { return }
            status = result
            run = nil
            await onFinished(result)
        }
    }

    /// Stops a run under way.
    func stop() {
        run?.cancel()
        run = nil
        status = .idle
    }

    func dismiss() {
        if run == nil { status = .idle }
    }

    private func runOnce(client: GroupClient, plan: PlanData, offline: Bool) async -> TeamWifiStatus {
        do {
            // This phone's changes travel as envelopes too, and a snapshot is
            // ready for a member away a long time.
            try await client.prepareWifi(plan: plan)
            guard let keys = client.wifiKeys() else {
                return .failed("Wi-Fi sync starts once your wedding plan has arrived on this phone.")
            }
            let run = WifiRun(team: client, plan: plan, keys: keys, offline: offline) { [weak self] in self?.status = $0 }
            return try await run.go()
        } catch is CancellationError {
            return .idle
        } catch {
            return .failed("Couldn't sync over Wi-Fi. Check that Wi-Fi is on, then try again.")
        }
    }
}

/// One run: looks for the team's phones until every other device has
/// synced, or the minute is up.
@MainActor
private final class WifiRun {
    private let team: GroupClient
    private let plan: PlanData
    private var keys: GroupClient.WifiKeys
    private let offline: Bool
    private let show: (TeamWifiStatus) -> Void
    private let endsAt = Date.now.addingTimeInterval(TeamWifiSync.searchSeconds)
    /// Device id → member name.
    private var synced: [String: String] = [:]
    /// Phones that answered (synced, refused or behind), by address: not
    /// tried again in this run (SRS R13.6b).
    private var doneHosts: Set<String> = []
    private var doneInstances: Set<String> = []
    private var connecting: Set<String> = []
    private var connections = 0
    private var applied = 0
    private var updateNeeded = false
    private var movedEpoch = false
    private var transport: BonjourTransport?
    private var tasks: [Task<Void, Never>] = []

    init(
        team: GroupClient, plan: PlanData, keys: GroupClient.WifiKeys, offline: Bool,
        show: @escaping (TeamWifiStatus) -> Void
    ) {
        self.team = team
        self.plan = plan
        self.keys = keys
        self.offline = offline
        self.show = show
    }

    // Every device of the other members who sync over Wi-Fi.
    private var otherDevices: Set<String> {
        let state = team.state
        return Set(state.roster.filter { $0.role != .vendor }.flatMap { $0.devices.map(\.id) }).subtracting([state.deviceId])
    }

    private var syncedNames: [String] {
        var seen: Set<String> = []
        return synced.values.sorted().filter { seen.insert($0).inserted }
    }

    func go() async throws -> TeamWifiStatus {
        show(.searching(endsAt: endsAt, synced: [], applied: 0, offline: offline))
        let transport = BonjourTransport(
            onIncoming: { [weak self] connection, host in
                Task { @MainActor in await self?.incoming(connection, host: host) }
            },
            onFound: { [weak self] attributes, endpoint in
                Task { @MainActor in self?.found(attributes, endpoint) }
            },
            maxIncoming: max(otherDevices.count, 1) + 1
        )
        self.transport = transport
        defer {
            transport.stop()
            tasks.forEach { $0.cancel() }
        }
        transport.start(tag: keys.announce)
        while Date.now < endsAt && !otherDevices.isSubset(of: Set(synced.keys)) {
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        return .done(synced: syncedNames, applied: applied, updateNeeded: updateNeeded, movedEpoch: movedEpoch, offline: offline)
    }

    private func incoming(_ connection: NWWifiConnection, host: String?) async {
        let current = keys
        let outcome: WifiExchange.Outcome
        do {
            try await connection.ready()
            outcome = try await WifiExchange(team).asServer(connection, k: current.key, myTag: current.announce)
        } catch {
            outcome = .refused
        }
        connection.close()
        await finish(outcome, host: host, instance: nil)
    }

    private func found(_ attributes: [String: String], _ endpoint: NWEndpoint) {
        guard let tag = attributes[BonjourTransport.tagKey], keys.lookFor[tag] != nil else { return }
        let instance = attributes[BonjourTransport.instanceKey] ?? ""
        guard !doneInstances.contains(instance), !connecting.contains(instance) else { return }
        connecting.insert(instance)
        tasks.append(Task { await connect(tag: tag, instance: instance, endpoint: endpoint) })
    }

    // Connects to a phone that announced a tag this phone looks for.
    private func connect(tag: String, instance: String, endpoint: NWEndpoint) async {
        defer { connecting.remove(instance) }
        // Both phones may find each other. The one with the larger instance
        // gives the other a moment to connect first, so usually only one
        // connection is made (SRS R13.3c).
        if let mine = transport?.instance, mine > instance {
            try? await Task.sleep(nanoseconds: UInt64(TeamWifiSync.yieldSeconds * 1e9))
        }
        while connections >= TeamWifiSync.maxConnections {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
        connections += 1
        defer { connections -= 1 }
        while !Task.isCancelled && Date.now < endsAt && !doneInstances.contains(instance) {
            guard let key = keys.lookFor[tag] else { return }
            let connection = NWWifiConnection(NWConnection(to: endpoint, using: .tcp))
            do {
                try await connection.ready()
            } catch {
                // Doesn't answer (yet): try again every 2 seconds.
                connection.close()
                try? await Task.sleep(nanoseconds: UInt64(TeamWifiSync.retrySeconds * 1e9))
                continue
            }
            let host = connection.remoteHost
            if let host, doneHosts.contains(host) {
                // It connected to this phone meanwhile.
                connection.close()
                doneInstances.insert(instance)
                return
            }
            let outcome: WifiExchange.Outcome
            do {
                outcome = try await WifiExchange(team).asClient(connection, k: key, serverTag: tag)
            } catch {
                // It answered but broke off or failed a check: not tried again in this run (SRS R13.6b).
                outcome = .refused
            }
            connection.close()
            await finish(outcome, host: host, instance: instance)
        }
    }

    // Applies one connection's outcome.
    private func finish(_ outcome: WifiExchange.Outcome, host: String?, instance: String?) async {
        if let host { doneHosts.insert(host) }
        if let instance { doneInstances.insert(instance) }
        let result: GroupClient.WifiResult
        do {
            result = try await team.finishWifi(outcome, plan: plan)
        } catch {
            return
        }
        applied += result.applied
        switch outcome {
        case .synced(let member, let device, let name, _):
            synced[device] = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? member.name : name
        case .updateNeeded:
            updateNeeded = true
        default:
            break
        }
        if result.movedEpoch {
            // A new group secret: announce and look with the new epoch's tags
            // for the rest of the minute.
            movedEpoch = true
            try? await team.prepareWifi(plan: plan)
            if let next = team.wifiKeys() {
                keys = next
                transport?.start(tag: next.announce)
            }
            doneHosts = []
            doneInstances = []
        }
        show(.searching(endsAt: endsAt, synced: syncedNames, applied: applied, offline: offline))
    }
}

/// Finds the team's other phones on the same Wi-Fi network and connects to
/// them directly, with Bonjour (DNS-SD): nothing goes through the internet.
/// The phone listens on a free port and announces `_rockgel-sync._tcp` with
/// the tag it answers to (`t`) and a random instance id (`i`), so it can
/// skip its own announcement without announcing anything that identifies it.
nonisolated final class BonjourTransport: @unchecked Sendable {
    static let serviceType = "_rockgel-sync._tcp"
    static let tagKey = "t"
    static let instanceKey = "i"

    let instance: String = GroupCrypto.randomBytes(6).map { String(format: "%02x", $0) }.joined()

    private let queue = DispatchQueue(label: "dev.ej6612.rockgel.wifi")
    private let onIncoming: @Sendable (NWWifiConnection, String?) -> Void
    private let onFound: @Sendable ([String: String], NWEndpoint) -> Void
    private let maxIncoming: Int
    private let lock = NSLock()
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var active = 0

    init(
        onIncoming: @escaping @Sendable (NWWifiConnection, String?) -> Void,
        onFound: @escaping @Sendable ([String: String], NWEndpoint) -> Void,
        maxIncoming: Int
    ) {
        self.onIncoming = onIncoming
        self.onFound = onFound
        self.maxIncoming = maxIncoming
    }

    /// Starts listening and announcing `tag`, and looking for other phones;
    /// or, if started already, announces `tag` instead.
    func start(tag: String) {
        let txt = NWTXTRecord([Self.tagKey: tag, Self.instanceKey: instance])
        let service = NWListener.Service(type: Self.serviceType, txtRecord: txt)
        lock.lock()
        defer { lock.unlock() }
        if let listener {
            listener.service = service
            return
        }
        guard let made = try? NWListener(using: .tcp) else { return }
        made.service = service
        made.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        made.start(queue: queue)
        listener = made

        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] _, changes in
            guard let self else { return }
            for change in changes {
                guard case .added(let result) = change, case .bonjour(let record) = result.metadata else { continue }
                let attributes = record.dictionary
                if attributes[Self.instanceKey] == self.instance { continue }
                self.onFound(attributes, result.endpoint)
            }
        }
        browser.start(queue: queue)
        self.browser = browser
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        listener?.cancel()
        listener = nil
        browser?.cancel()
        browser = nil
    }

    private func accept(_ connection: NWConnection) {
        let host: String? = if case .hostPort(let host, _) = connection.endpoint { "\(host)" } else { nil }
        let admitted: Bool = lock.withLock {
            guard active < maxIncoming else { return false }
            active += 1
            return true
        }
        guard admitted else {
            connection.cancel()
            return
        }
        let wrapped = NWWifiConnection(connection) { [weak self] in
            guard let self else { return }
            self.lock.withLock { self.active -= 1 }
        }
        onIncoming(wrapped, host)
    }
}

/// An `NWConnection` as a `WifiConnection`.
nonisolated final class NWWifiConnection: WifiConnection, @unchecked Sendable {
    private let connection: NWConnection
    private let onClose: (() -> Void)?
    private let lock = NSLock()
    private var closed = false
    private var buffer = Data()

    init(_ connection: NWConnection, onClose: (() -> Void)? = nil) {
        self.connection = connection
        self.onClose = onClose
    }

    /// The other phone's address, once connected.
    var remoteHost: String? {
        guard case .hostPort(let host, _)? = connection.currentPath?.remoteEndpoint else { return nil }
        return "\(host)"
    }

    /// Starts the connection and waits until it is ready, for up to the handshake's time.
    func ready() async throws {
        let queue = DispatchQueue(label: "dev.ej6612.rockgel.wifi.connection")
        let timeout = Task {
            try await Task.sleep(nanoseconds: UInt64(WifiChannel.handshakeTimeout * 1e9))
            connection.cancel()
        }
        defer { timeout.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let resumed = Resumed()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if resumed.first() { continuation.resume() }
                case .failed(let error), .waiting(let error):
                    if resumed.first() { continuation.resume(throwing: error) }
                case .cancelled:
                    if resumed.first() { continuation.resume(throwing: CancellationError()) }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    func receive(_ count: Int, timeout: TimeInterval) async throws -> Data {
        // A read that waits too long ends the connection, which ends the read.
        let timer = Task { [connection] in
            try await Task.sleep(nanoseconds: UInt64(timeout * 1e9))
            connection.cancel()
        }
        defer { timer.cancel() }
        while buffer.count < count {
            let chunk = try await receiveSome(count - buffer.count)
            buffer += chunk
        }
        let out = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return out
    }

    private func receiveSome(_ wanted: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: min(wanted, 1 << 20)) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(throwing: WifiProtocolError(message: "The other phone closed the connection"))
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    func close() {
        let first: Bool = lock.withLock {
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        connection.cancel()
        onClose?()
    }
}

/// True only the first time `first()` is called: a continuation resumes once.
nonisolated private final class Resumed: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func first() -> Bool {
        lock.withLock {
            defer { done = true }
            return !done
        }
    }
}
