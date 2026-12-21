//
//  TeamWifiSync.swift
//  Project iRockgel
//

import Foundation
import Network
import UIKit

/// What a team Wi-Fi sync is doing, for the Sharing screen.
enum TeamWifiStatus: Equatable {
    case idle
    /// Looking for the team's phones on this Wi-Fi until `endsAt`; `synced`
    /// are the names done so far. `offline`: started by Sync Now, because the
    /// server couldn't be reached.
    case searching(endsAt: Date, synced: [String], applied: Int, offline: Bool)
    /// Finished. `updateNeeded`: a member's phone speaks a newer Wi-Fi sync.
    /// `movedEpoch`: this phone got a new group secret it had missed (SRS R13.5c).
    case done(synced: [String], applied: Int, updateNeeded: Bool, movedEpoch: Bool, offline: Bool)
    case failed(String)

    /// What a finished run did, in a sentence or two.
    var summary: String? {
        switch self {
        case .done(let synced, let applied, _, _, let offline):
            let start = offline ? "The server couldn't be reached. " : ""
            guard !synced.isEmpty else {
                return start
                    + "No one from your team was found syncing on this Wi-Fi. Make sure they tap Sync over Wi-Fi too."
            }
            let changes = switch applied {
            case 0: "No changes came in."
            case 1: "1 change came in."
            default: "\(applied) changes came in."
            }
            return start + "Synced with \(synced.formatted(.list(type: .and))) over Wi-Fi. " + changes
        case .failed(let message):
            return message
        default:
            return nil
        }
    }
}

/// Wi-Fi sync with the phones of the wedding team (docs/sync-protocol.md,
/// "Wi-Fi sync", SRS R13), with no pairing: every member's phone already
/// has the team's keys. For a server-first team it is the way to sync where
/// the server can't be reached, such as a venue with no signal (SRS R13.3b).
///
/// A run announces this phone and looks for the others for up to 60
/// seconds, only after the user asked for it (SRS R13.3a), and syncs once
/// with each member it finds that is also syncing (SRS R13.3c). It ends
/// early once it has synced with every other device in the roster. The
/// Android app's version is `TeamWifiSync.kt`.
@Observable
final class TeamWifiSync {
    /// How long a run looks for the team's phones (SRS R13.3c).
    static let searchSeconds: TimeInterval = 60
    static let tagAttribute = "t"
    private static let maxConnections = 8
    private static let retry = Duration.seconds(2)
    private static let yield = Duration.seconds(3)
    private static let poll = Duration.milliseconds(500)

    private(set) var status: TeamWifiStatus = .idle
    private var run: Task<Void, Never>?
    private var current: Run?
    /// Counts runs, so a stopped run's ending leaves a newer one alone.
    private var generation = 0
    private var background = UIBackgroundTaskIdentifier.invalid

    var isRunning: Bool { run != nil }

    private let plan: PlanSync
    private let client: () -> GroupClient?

    init(plan: PlanSync, client: @escaping () -> GroupClient?) {
        self.plan = plan
        self.client = client
    }

    /// Starts a run, unless one is under way. `onFinished` is called after it, with what it did.
    func start(offline: Bool = false, onFinished: @escaping (TeamWifiStatus) async -> Void = { _ in }) {
        guard run == nil else { return }
        generation += 1
        let mine = generation
        status = .searching(endsAt: Date().addingTimeInterval(Self.searchSeconds), synced: [], applied: 0,
                            offline: offline)
        // Carries on for as long as iOS allows if the user leaves the app (SRS R13.3e); stops when it runs out.
        background = UIApplication.shared.beginBackgroundTask(withName: "Wi-Fi sync") { [weak self] in
            MainActor.assumeIsolated { self?.stop() }
        }
        run = Task {
            let result = await runOnce(offline: offline)
            guard generation == mine else { return }
            current = nil
            run = nil
            status = result
            endBackground()
            await onFinished(result)
        }
    }

    private func endBackground() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    /// Stops a run under way.
    func stop() {
        generation += 1
        current?.stop()
        run?.cancel()
        run = nil
        current = nil
        status = .idle
        endBackground()
    }

    func dismiss() {
        if run == nil { status = .idle }
    }

    private func runOnce(offline: Bool) async -> TeamWifiStatus {
        guard let team = client() else { return .failed("Join a wedding team to sync over Wi-Fi.") }
        do {
            // This phone's changes travel as envelopes too, and a snapshot is ready for a member away a long time.
            try await team.prepareWifi(plan: plan)
        } catch {
            return .failed("Couldn't get this phone's changes ready to sync. Try again.")
        }
        guard let keys = team.wifiKeys(plan: plan) else {
            if team.syncHasEnded(plan: plan) || team.state.removed {
                return .failed("Syncing with your wedding team has stopped, so there's nothing to sync over Wi-Fi.")
            }
            return .failed("Wi-Fi sync starts once your wedding plan has arrived on this phone.")
        }
        let others = team.state.roster.filter { $0.role != .vendor && $0.id != team.state.myId }
        guard !others.isEmpty else {
            return .failed("No one else is in your wedding team yet. Invite them below, then sync over Wi-Fi.")
        }
        guard !Task.isCancelled else { return .idle }
        let run = Run(owner: self, team: team, plan: plan, keys: keys, offline: offline)
        current = run
        do {
            return try await run.go()
        } catch {
            run.stop()
            return .failed("Couldn't sync over Wi-Fi. Check that Wi-Fi is on, then try again.")
        }
    }

    fileprivate func report(_ status: TeamWifiStatus) {
        if run != nil { self.status = status }
    }

    // One run: looks for the team's phones until every other device has synced, or the minute is up.
    private final class Run {
        private weak var owner: TeamWifiSync?
        private let team: GroupClient
        private let plan: PlanSync
        private var keys: GroupClient.WifiKeys
        private let offline: Bool
        private let endsAt = Date().addingTimeInterval(TeamWifiSync.searchSeconds)
        private let transport = LanTransport()
        /// Device id → member name.
        private var synced: [String: String] = [:]
        /// Services that answered (synced, refused or behind): not tried again in this run (SRS R13.6b).
        private var doneServices: Set<String> = []
        private var connecting: Set<String> = []
        private var outgoing = 0
        private var applied = 0
        private var updateNeeded = false
        private var movedEpoch = false
        private var stopped = false

        init(owner: TeamWifiSync, team: GroupClient, plan: PlanSync, keys: GroupClient.WifiKeys, offline: Bool) {
            self.owner = owner
            self.team = team
            self.plan = plan
            self.keys = keys
            self.offline = offline
        }

        // Every device of the other members who sync over Wi-Fi.
        private var otherDevices: Set<String> {
            Set(team.state.roster.filter { $0.role != .vendor }.flatMap { $0.devices.map(\.id) })
                .subtracting([team.state.deviceId])
        }

        private var allSynced: Bool { otherDevices.isSubset(of: Set(synced.keys)) }
        private var timeLeft: Bool { Date() < endsAt && !stopped && !Task.isCancelled }

        func go() async throws -> TeamWifiStatus {
            report()
            transport.onIncoming = { [weak self] stream, _ in
                guard let self else { return }
                let current = keys
                let outcome: WifiExchange.Outcome
                do {
                    outcome = try await WifiExchange(client: team).asServer(stream, k: current.key,
                                                                             myTag: current.announce)
                } catch {
                    outcome = .refused
                }
                await finish(outcome, service: nil)
            }
            transport.onFound = { [weak self] attributes, endpoint in
                Task { await self?.connect(attributes, endpoint) }
            }
            // Each other phone connects at most once at a time, plus room for one stranger.
            transport.maxIncoming = max(otherDevices.count, 1) + 1
            defer { stop() }
            try transport.start(attributes: [TeamWifiSync.tagAttribute: keys.announce])
            while timeLeft && !allSynced {
                try? await Task.sleep(for: TeamWifiSync.poll)
            }
            return .done(synced: names, applied: applied, updateNeeded: updateNeeded, movedEpoch: movedEpoch,
                         offline: offline)
        }

        func stop() {
            stopped = true
            transport.stop()
        }

        private var names: [String] {
            var seen = Set<String>()
            return synced.values.filter { seen.insert($0).inserted }.sorted()
        }

        private func report() {
            owner?.report(.searching(endsAt: endsAt, synced: names, applied: applied, offline: offline))
        }

        // Applies one connection's outcome.
        private func finish(_ outcome: WifiExchange.Outcome, service: String?) async {
            // Stopped, perhaps because this phone left the team: nothing more is applied.
            guard !stopped else { return }
            if let service { doneServices.insert(service) }
            let result = await team.finishWifi(outcome, plan: plan)
            applied += result.applied
            switch outcome {
            case .synced(let member, let device, let name, _):
                synced[device] = name.isEmpty ? member.name : name
            case .updateNeeded:
                updateNeeded = true
            default:
                break
            }
            if result.movedEpoch {
                // A new group secret: announce and look with the new epoch's tags for the rest of the minute.
                movedEpoch = true
                try? await team.prepareWifi(plan: plan)
                if let next = team.wifiKeys(plan: plan) {
                    keys = next
                    try? transport.start(attributes: [TeamWifiSync.tagAttribute: next.announce])
                }
                doneServices.removeAll()
            }
            if !stopped { report() }
        }

        // Connects to a phone that announced a tag this phone looks for.
        private func connect(_ attributes: [String: String], _ endpoint: NWEndpoint) async {
            guard let tag = attributes[TeamWifiSync.tagAttribute], keys.lookFor[tag] != nil else { return }
            let service = "\(endpoint)"
            guard !doneServices.contains(service), connecting.insert(service).inserted else { return }
            defer { connecting.remove(service) }
            // Both phones may find each other. The one with the larger instance
            // gives the other a moment to connect first, so usually only one
            // connection is made (SRS R13.3c).
            if transport.instanceID > attributes[LanTransport.instanceAttribute] ?? "" {
                try? await Task.sleep(for: TeamWifiSync.yield)
            }
            while timeLeft && !allSynced && outgoing >= TeamWifiSync.maxConnections {
                try? await Task.sleep(for: TeamWifiSync.poll)
            }
            outgoing += 1
            defer { outgoing -= 1 }
            while timeLeft && !allSynced && !doneServices.contains(service) {
                // After a move to a new group secret, the old tag may no longer be looked for.
                guard let key = keys.lookFor[tag] else { return }
                let stream: NetworkStream
                do {
                    stream = try await transport.connect(to: endpoint)
                } catch {
                    try? await Task.sleep(for: TeamWifiSync.retry) // doesn't answer (yet)
                    continue
                }
                let outcome: WifiExchange.Outcome
                do {
                    outcome = try await WifiExchange(client: team).asClient(stream, k: key, serverTag: tag)
                } catch is WifiNoAnswer {
                    // Busy with another phone: try again shortly.
                    stream.close()
                    try? await Task.sleep(for: TeamWifiSync.retry)
                    continue
                } catch {
                    // It answered but broke off or failed a check: not tried again in this run (SRS R13.6b).
                    outcome = .refused
                }
                stream.close()
                await finish(outcome, service: service)
            }
        }
    }
}
