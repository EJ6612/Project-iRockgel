//
//  WifiSyncTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Wi-Fi sync (SRS R13): the protocol's tags, keys and frames, the
/// encrypted connection, and two phones syncing over an in-memory pipe.
@MainActor
struct WifiSyncTests {

    // MARK: Values worked out separately from docs/sync-protocol.md

    @Test func tagsMatchTheProtocol() {
        let secret = GroupSecret(bytes: Data(0..<32))
        #expect(hex(secret.wifiKey) == "4282ef5041caac9a89a90204f0c526861d61039414fdc6e2903af727e4808675")
        #expect(WifiTags.tag(key: secret.wifiKey, hour: 493_000) == "b3007688a371f5ec")
        // Whole hours, and the hours either side for clock differences.
        #expect(WifiTags.hour(493_000 * WifiTags.hourMillis + 3_599_999) == 493_000)
        #expect(WifiTags.hour(-1) == -1)
        let around = WifiTags.around(key: secret.wifiKey, now: 493_000 * WifiTags.hourMillis)
        #expect(around.count == 3)
        #expect(around[1] == "b3007688a371f5ec")
    }

    @Test func connectionKeysMatchTheProtocol() {
        let k = GroupSecret(bytes: Data(0..<32)).wifiKey
        let keys = WifiChannel.keys(k: k, shared: Data(repeating: 7, count: 32),
                                    transcript: GroupCrypto.sha256(Data("abc".utf8)))
        #expect(hex(keys.c2s) == "2b71d156c60a09f6d825e7049feb9fd85f7449bf3e4e30707f86b5f93bcd1d42")
        #expect(hex(keys.s2c) == "981aad9f9ce1a32a3aa1394c70d6a60fb92108d37b3cb3defa1d46522551aa5b")
    }

    @Test func framesAreTheProtocolsJSON() throws {
        let hello = WifiHello(protocolVersion: 2, memberId: "m", device: "d", epoch: 1, name: "Alex", role: .partner,
                              lastSeen: nil, sig: "s")
        let object = try JSONDecoder().decode([String: JSONValue].self, from: WifiFrame.hello(hello).encoded())
        #expect(object["type"] == .string("hello"))
        #expect(object["protocol"] == .number(2))
        #expect(object["lastSeen"] == nil)
        #expect(try WifiFrame.decode(WifiFrame.hello(hello).encoded()) == .hello(hello))
        for frame in [WifiFrame.have(["a"]), .envelopes(["b", "c"]), .done, .rekey("r")] {
            #expect(try WifiFrame.decode(frame.encoded()) == frame)
        }

        // As Android's kotlinx.serialization writes them, with a field this app doesn't know.
        let android = #"{"type":"hello","protocol":2,"memberId":"m","device":"d","epoch":3,"name":"Sam","#
            + #""role":"viewer","lastSeen":[1765000000000,2,"d"],"sig":"x","later":true}"#
        guard case .hello(let theirs) = try WifiFrame.decode(Data(android.utf8)) else {
            Issue.record("Not a hello")
            return
        }
        #expect(theirs.role == .viewer)
        #expect(theirs.lastSeen == Stamp(1_765_000_000_000, 2, "d"))
        #expect(try WifiFrame.decode(Data(#"{"type":"done"}"#.utf8)) == .done)
        #expect(throws: WifiProtocolError.self) { try WifiFrame.decode(Data(#"{"type":"vendor-view"}"#.utf8)) }
        #expect(throws: WifiProtocolError.self) { try WifiFrame.decode(Data("nope".utf8)) }
    }

    // MARK: The connection

    @Test func theConnectionCarriesFramesBothWays() async throws {
        let (a, b) = MemoryStream.pair()
        let k = GroupSecret(bytes: GroupKeys.newSecret()).wifiKey
        async let serverSide = WifiChannel.server(b, k: k, myTag: "tag")
        let client = try await WifiChannel.client(a, k: k, serverTag: "tag")
        let server = try await serverSide
        #expect(client.transcript == server.transcript)
        try await client.send(.have(["x"]))
        #expect(try await server.receive() == .have(["x"]))
        try await server.send(.done)
        try await server.send(.rekey("second"))
        #expect(try await client.receive() == .done)
        #expect(try await client.receive() == .rekey("second"))
    }

    @Test func aPhoneWithoutTheKeyCantTalk() async throws {
        let (a, b) = MemoryStream.pair()
        async let serverSide = WifiChannel.server(b, k: GroupSecret(bytes: GroupKeys.newSecret()).wifiKey, myTag: "t")
        let client = try await WifiChannel.client(a, k: GroupSecret(bytes: GroupKeys.newSecret()).wifiKey,
                                                  serverTag: "t")
        let server = try await serverSide
        try await client.send(.done)
        await #expect(throws: WifiProtocolError.self) { try await server.receive() }
    }

    @Test func aPhoneThatSaysNothingIsNotARefusal() async throws {
        let (a, b) = MemoryStream.pair()
        b.close()
        await #expect(throws: WifiNoAnswer.self) {
            try await WifiChannel.client(a, k: Data(count: 32), serverTag: "t")
        }
    }

    // MARK: Two phones

    @Test func aViewerGetsThePartnersChangesOverWifiOnce() async throws {
        let team = try Team()
        team.partner.setWeddingDate("2027-04-17")
        try await team.partner.client.prepareWifi(plan: team.partner.plan)

        let tag = WifiTags.tag(key: team.secret.wifiKey, hour: 1)
        let first = try await team.sync(client: team.viewer, server: team.partner, tag: tag)
        guard case .synced(let member, _, let name, let received) = first.client else {
            Issue.record("Not synced: \(first.client)")
            return
        }
        #expect(member.id == team.partner.id)
        #expect(name == "Pat")
        // The viewer has applied nothing from the team yet, so a snapshot comes first, then the change.
        #expect(received.count == 2)
        _ = await team.viewer.client.finishWifi(first.client, plan: team.viewer.plan)
        #expect(team.viewer.weddingDate == "2027-04-17")
        // The change is logged, to pass on (a viewer can't send it online); the snapshot isn't.
        #expect(team.viewer.client.log.entries(epoch: 1).count == 1)
        let entry = try #require(team.viewer.client.log.entries(epoch: 1).first)
        #expect(entry.received)
        #expect(!entry.onMailbox)
        _ = await team.partner.client.finishWifi(first.server, plan: team.partner.plan)

        // Synced again, nothing new travels.
        let second = try await team.sync(client: team.partner, server: team.viewer, tag: tag)
        guard case .synced(_, _, _, let again) = second.client, case .synced(_, _, _, let back) = second.server else {
            Issue.record("Not synced again")
            return
        }
        #expect(again.isEmpty)
        #expect(back.isEmpty)
    }

    @Test func anEnvelopeTooLargeToKeepDoesntStallTheExchange() async throws {
        let team = try Team()
        // Larger than a group mailbox message can be: the other phone skips it, and carries on.
        let large = Data(repeating: 1, count: 4 * 1024 * 1024 + 1)
        team.partner.client.log.add(large, epoch: 1, at: 1, received: true)
        let tag = WifiTags.tag(key: team.secret.wifiKey, hour: 1)
        let result = try await team.sync(client: team.viewer, server: team.partner, tag: tag)
        guard case .synced(_, _, _, let received) = result.client else {
            Issue.record("Not synced: \(result.client)")
            return
        }
        #expect(!received.contains(large))
    }

    @Test func anEnvelopeThatFailsItsChecksIsNotPassedOn() async throws {
        let team = try Team()
        let outcome = WifiExchange.Outcome.synced(member: team.partner.member, device: team.partner.id, name: "Pat",
                                                  received: [Data("not an envelope".utf8)])
        _ = await team.viewer.client.finishWifi(outcome, plan: team.viewer.plan)
        #expect(team.viewer.client.log.entries(epoch: 1).isEmpty)
    }

    @Test func stoppingThenStartingKeepsTheNewRun() async throws {
        let team = try Team()
        let wifi = TeamWifiSync(plan: team.viewer.plan) { team.viewer.client }
        wifi.start()
        wifi.stop()
        wifi.start()
        try await Task.sleep(for: .milliseconds(500))
        #expect(wifi.isRunning)
        guard case .searching = wifi.status else {
            Issue.record("Not searching: \(wifi.status)")
            return
        }
        wifi.stop()
        #expect(wifi.status == .idle)
    }

    @Test func someoneNotInTheRosterIsRefused() async throws {
        let team = try Team()
        // A removed member still holds the group secret, but isn't in the roster (SRS R13.6b).
        let outsider = try Phone(name: "Lee", role: .viewer, secret: team.secret)
        outsider.adopt(roster: [outsider.member, team.partner.member])
        let tag = WifiTags.tag(key: team.secret.wifiKey, hour: 1)
        let result = try await team.sync(client: outsider, server: team.partner, tag: tag)
        guard case .refused = result.server else {
            Issue.record("Not refused: \(result.server)")
            return
        }
    }

    // MARK: Over the network

    /// Two phones' runs find each other by DNS-SD and sync over TCP, as on a real Wi-Fi network.
    @Test(.timeLimit(.minutes(2))) func twoPhonesFindEachOtherAndSync() async throws {
        let team = try Team()
        team.partner.setWeddingDate("2027-04-17")
        let partnerRun = TeamWifiSync(plan: team.partner.plan) { team.partner.client }
        let viewerRun = TeamWifiSync(plan: team.viewer.plan) { team.viewer.client }
        var results: [String: TeamWifiStatus] = [:]
        partnerRun.start { results["partner"] = $0 }
        viewerRun.start { results["viewer"] = $0 }
        #expect(partnerRun.isRunning)
        while results.count < 2 {
            try await Task.sleep(for: .milliseconds(200))
        }
        guard case .done(let viewerSynced, _, _, _, _) = results["viewer"],
              case .done(let partnerSynced, _, _, _, _) = results["partner"]
        else {
            Issue.record("Not done: \(results)")
            return
        }
        #expect(viewerSynced == ["Pat"])
        #expect(partnerSynced == ["Sam"])
        #expect(team.viewer.weddingDate == "2027-04-17")
    }

    // MARK: Helpers

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    /// A partner and a viewer in one team, without a server.
    @MainActor
    final class Team {
        let secret = GroupSecret(bytes: GroupKeys.newSecret())
        let partner: Phone
        let viewer: Phone

        init() throws {
            partner = try Phone(name: "Pat", role: .partner, secret: secret)
            viewer = try Phone(name: "Sam", role: .viewer, secret: secret)
            partner.adopt(roster: [partner.member, viewer.member])
            viewer.adopt(roster: [partner.member, viewer.member])
        }

        /// One Wi-Fi exchange: `client` connects to `server`, which announced `tag`.
        func sync(client: Phone, server: Phone,
                  tag: String) async throws -> (client: WifiExchange.Outcome, server: WifiExchange.Outcome) {
            let (a, b) = MemoryStream.pair()
            let k = secret.wifiKey
            // As the transport does, the server's end closes once it's done.
            async let serverOutcome = {
                defer { b.close() }
                return try await WifiExchange(client: server.client).asServer(b, k: k, myTag: tag)
            }()
            // A connection the server closed is, to the client, refused.
            let clientOutcome = (try? await WifiExchange(client: client.client).asClient(a, k: k, serverTag: tag))
                ?? .refused
            return (clientOutcome, try await serverOutcome)
        }
    }

    /// One phone of the team: its member, whose single device signs with the identity key.
    @MainActor
    final class Phone {
        let id = GroupKeys.newID()
        let name: String
        let role: TeamRole
        let secret: GroupSecret
        let signing = GroupCrypto.newSigningKey()
        let agreement = GroupCrypto.newAgreementKey()
        let container: ModelContainer
        let defaults: UserDefaults
        let plan: PlanSync
        private(set) var client: GroupClient!

        init(name: String, role: TeamRole, secret: GroupSecret) throws {
            self.name = name
            self.role = role
            self.secret = secret
            container = try ModelContainer(for: AppModelContainer.schema,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            defaults = UserDefaults(suiteName: "wifi-tests-\(UUID().uuidString)")!
            defaults.set(id, forKey: "sync_device_id")
            container.mainContext.insert(EventCategory(style: .otherDefault))
            try container.mainContext.save()
            plan = PlanSync(container: container, defaults: defaults, file: nil)
        }

        var member: Member {
            Member(id: id, role: role, name: name, signingPub: GroupCrypto.b64(signing.publicKey),
                   agreementPub: GroupCrypto.b64(agreement.publicKey),
                   devices: [MemberDevice(id: id, signingPub: GroupCrypto.b64(signing.publicKey))])
        }

        func adopt(roster: [Member]) {
            var state = GroupState(
                group: GroupRecord(method: .server, server: "https://rockgel.invalid", createdAt: 1), myId: id,
                deviceId: id, role: role, signingPrivate: GroupCrypto.b64(signing.privateKey),
                signingPublic: GroupCrypto.b64(signing.publicKey), agreementPrivate: GroupCrypto.b64(agreement.privateKey),
                agreementPublic: GroupCrypto.b64(agreement.publicKey),
                deviceSigningPrivate: GroupCrypto.b64(signing.privateKey),
                deviceSigningPublic: GroupCrypto.b64(signing.publicKey), accountId: nil,
                deviceSecret: GroupCrypto.b64(GroupKeys.newSecret()), inboxSecret: GroupCrypto.b64(GroupKeys.newSecret()),
                groupSecret: GroupCrypto.b64(secret.bytes))
            state.roster = roster
            client = GroupClient(state) { _ in }
        }

        var weddingDate: String? { defaults.string(forKey: StorageKeys.weddingDate) }

        func setWeddingDate(_ day: String) {
            defaults.set(day, forKey: StorageKeys.weddingDate)
            plan.scan()
        }
    }
}

/// Both ends of an in-memory connection.
nonisolated final class MemoryStream: WifiStream, @unchecked Sendable {
    private let incoming: Buffer
    private let outgoing: Buffer

    private init(incoming: Buffer, outgoing: Buffer) {
        self.incoming = incoming
        self.outgoing = outgoing
    }

    static func pair() -> (MemoryStream, MemoryStream) {
        let one = Buffer(), two = Buffer()
        return (MemoryStream(incoming: one, outgoing: two), MemoryStream(incoming: two, outgoing: one))
    }

    func write(_ data: Data) async throws {
        try await outgoing.append(data)
    }

    func read(exactly count: Int, timeout: Duration) async throws -> Data {
        try await incoming.take(count, timeout: timeout)
    }

    func close() {
        let (a, b) = (incoming, outgoing)
        Task {
            await a.close()
            await b.close()
        }
    }

    struct Closed: Error {}

    actor Buffer {
        private var data = Data()
        private var closed = false

        func append(_ more: Data) throws {
            guard !closed else { throw Closed() }
            data.append(more)
        }

        func close() { closed = true }

        func take(_ count: Int, timeout: Duration) async throws -> Data {
            let deadline = ContinuousClock.now + timeout
            while data.count < count {
                if closed || ContinuousClock.now > deadline { throw Closed() }
                try await Task.sleep(for: .milliseconds(1))
            }
            let taken = data.prefix(count)
            data.removeFirst(count)
            return Data(taken)
        }
    }
}
