//
//  TeamServerTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Runs the team code against a real Rockgel server, as three phones: a
/// partner and two viewers. Skipped unless `ROCKGEL_TEST_SERVER` names a
/// local test server, such as https://localhost:18443; it makes accounts and
/// teams there. Pass it to the test run as `TEST_RUNNER_ROCKGEL_TEST_SERVER`. Each run makes three
/// accounts, so run the server with a higher `ROCKGEL_ACCOUNTS_PER_IP_HOUR`.
///
/// Restoring needs a backup, which the server makes only of a finished day.
/// With `ROCKGEL_TEST_WAIT_FILE` set, the test waits (up to 3 minutes) for
/// that file to appear, so the team cloud can be dated a day back first:
/// `UPDATE team_clouds SET updated_at = updated_at - interval '1 day'`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["ROCKGEL_TEST_SERVER"] != nil), .serialized)
struct TeamServerTests {
    private let server = ProcessInfo.processInfo.environment["ROCKGEL_TEST_SERVER"] ?? ""
    private let waitFile = ProcessInfo.processInfo.environment["ROCKGEL_TEST_WAIT_FILE"]

    /// One phone: its plan, and its team once it has one.
    @MainActor
    final class Phone {
        let container: ModelContainer
        let defaults: UserDefaults
        let plan: PlanSync
        let deviceID = GroupKeys.newID()
        var state: GroupState?
        var client: GroupClient?

        init(name: String) throws {
            container = try ModelContainer(for: AppModelContainer.schema,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            defaults = UserDefaults(suiteName: "team-server-tests-\(UUID().uuidString)")!
            defaults.set(deviceID, forKey: "sync_device_id")
            defaults.set(name, forKey: StorageKeys.partnerOneName)
            container.mainContext.insert(EventCategory(style: .otherDefault))
            try container.mainContext.save()
            plan = PlanSync(container: container, defaults: defaults, file: nil)
        }

        func adopt(_ state: GroupState) {
            self.state = state
            client = GroupClient(state) { [weak self] next in self?.state = next }
        }

        @discardableResult
        func sync() async throws -> GroupClient.SyncResult {
            plan.scan()
            return try await client!.sync(plan: plan)
        }

        var weddingDate: String? { defaults.string(forKey: StorageKeys.weddingDate) }

        func setWeddingDate(_ day: String) {
            defaults.set(day, forKey: StorageKeys.weddingDate)
            plan.scan()
        }
    }

    private func makeAccount(_ phone: Phone) async throws -> AccountState {
        try await Accounts.create(
            server: server, username: "it_" + GroupCrypto.b64(GroupCrypto.randomBytes(6)).filter(\.isLetter).prefix(10),
            password: GroupCrypto.b64(GroupCrypto.randomBytes(18)), recoveryCode: GroupCrypto.b64(GroupCrypto.randomBytes(18)),
            device: NewDevice(id: phone.deviceID, name: "Test phone"), iterations: 1_000)
    }

    private func makePartner() async throws -> (Phone, AccountState) {
        let phone = try Phone(name: "Pat")
        let account = try await Accounts.create(
            server: server, username: "it_" + GroupCrypto.b64(GroupCrypto.randomBytes(6)).filter(\.isLetter).prefix(10),
            password: GroupCrypto.b64(GroupCrypto.randomBytes(18)), recoveryCode: GroupCrypto.b64(GroupCrypto.randomBytes(18)),
            device: NewDevice(id: phone.deviceID, name: "Test partner"), iterations: 1_000)
        phone.setWeddingDate("2027-04-17")
        let state = try await GroupClient.createServerGroup(account: account, name: "Pat",
                                                            sentUpToSeq: phone.plan.latestSeq)
        phone.adopt(state)
        try await phone.sync()
        return (phone, account)
    }

    /// The partner invites a viewer, who asks to join; the partner approves.
    /// `profile`: the phone's own name, when it isn't the one typed to join.
    private func join(_ name: String, profile: String? = nil, partner: Phone,
                      role: TeamRole = .viewer) async throws -> Phone {
        let phone = try Phone(name: profile ?? name)
        let account = role == .viewer ? nil : try await makeAccount(phone)
        let link = try await partner.client!.createInvite(role: role)
        let pending = try await GroupJoin.start(link: link, name: name, deviceID: phone.deviceID, account: account)
        let invite = try #require(partner.state?.myInvites.last)
        guard case .requested(let asked, let code) = try await partner.client!.checkInvite(invite.id) else {
            Issue.record("No join request")
            throw CancellationError()
        }
        #expect(asked == name)
        #expect(code == pending.code)
        _ = try await partner.client!.approveInvite(invite.id, plan: partner.plan)
        guard case .approved(let state) = try await GroupJoin.poll(pending) else {
            Issue.record("Not approved")
            throw CancellationError()
        }
        phone.plan.prepareForJoining()
        phone.adopt(state)
        try await GroupJoin.confirm(pending)
        try await phone.sync()
        return phone
    }

    private func waitForTheDayToEnd() async throws {
        guard let waitFile else { return }
        print("ROCKGEL_TEST: waiting for \(waitFile)")
        for _ in 0..<180 {
            if FileManager.default.fileExists(atPath: waitFile) { return }
            try await Task.sleep(for: .seconds(1))
        }
        Issue.record("Timed out waiting for \(waitFile)")
    }

    @Test func removingAViewerMovesTheTeamToANewSecretAndARestoreReachesEveryone() async throws {
        let (partner, _) = try await makePartner()
        let staying = try await join("Sam", partner: partner)
        let leaving = try await join("Lee", partner: partner)
        try await partner.sync()
        try await staying.sync()
        #expect(staying.weddingDate == "2027-04-17")
        #expect(leaving.weddingDate == "2027-04-17")
        #expect(partner.state?.roster.count == 3)
        #expect(staying.state?.roster.count == 3)

        try await waitForTheDayToEnd()

        // A partner removes Lee (SRS R11.6f).
        let leavingID = try #require(leaving.state?.myId)
        try await partner.client!.removeMember(leavingID, plan: partner.plan)
        let after = try #require(partner.state)
        #expect(after.removal == nil)
        #expect(after.epoch == 2)
        #expect(after.roster.count == 2)
        #expect(after.earlierSecrets?.map(\.epoch) == [1])
        #expect(after.rekeyBundle?.rekeys.map(\.member) == [staying.state!.myId])

        // Sam moves to the new secret; Lee can't use either mailbox.
        try await staying.sync()
        #expect(staying.state?.epoch == 2)
        #expect(staying.state?.roster.map(\.id).contains(leavingID) == false)
        try await leaving.sync()
        #expect(leaving.state?.removed == true)
        // Its old mailbox is gone (404): it can't tell removal from the team's data being deleted.
        #expect(leaving.state?.endReason == .gone)

        // Changes after reach only those still in the team.
        partner.setWeddingDate("2027-05-01")
        try await partner.sync()
        try await staying.sync()
        #expect(staying.weddingDate == "2027-05-01")
        #expect(leaving.weddingDate == "2027-04-17")

        // A partner keeps syncing on for 30 more days (SRS R11.4f).
        try await partner.client!.extendSync(plan: partner.plan)
        try await staying.sync()
        #expect(staying.state?.syncExtended == true)

        // Restoring yesterday's backup, from before the new secret (SRS R11.7f, R11.7g).
        guard waitFile != nil else { return }
        let backups = try await partner.client!.cloudBackups()
        let backup = try #require(backups.first)
        #expect(backup.epoch == 1)
        #expect(partner.client!.canOpen(backup))
        #expect(!staying.client!.canOpen(backup))
        try await partner.client!.restoreBackup(backup, plan: partner.plan)
        #expect(partner.weddingDate == "2027-04-17")
        try await staying.sync()
        #expect(staying.weddingDate == "2027-04-17")
        #expect(staying.state?.restoredDay == backup.day)
        // The restore is itself in the team cloud, for a phone that loads it later.
        try await partner.sync()
        #expect(partner.state?.cloudPending == false)
    }

    // A coordinator whose Profile has the couple's names joins as "Sam": the
    // first syncs keep that name, and a later change of their own name still
    // reaches the team (SRS R11.5a).
    @Test func theNameTypedWhenJoiningStays() async throws {
        let (partner, _) = try await makePartner()
        let coordinator = try await join("Sam", profile: "Pat", partner: partner, role: .coordinator)
        try await coordinator.sync()
        try await partner.sync()
        let id = try #require(coordinator.state?.myId)
        #expect(coordinator.state?.me?.name == "Sam")
        #expect(partner.state?.member(id)?.name == "Sam")

        coordinator.defaults.set("Samira", forKey: StorageKeys.partnerOneName)
        try await coordinator.sync()
        try await partner.sync()
        #expect(coordinator.state?.me?.name == "Samira")
        #expect(partner.state?.member(id)?.name == "Samira")
    }

    @Test func aPartnerWhoLeavesIsRemovedByTheOther() async throws {
        let (partner, _) = try await makePartner()
        let other = try await join("Alex", partner: partner, role: .partner)
        let viewer = try await join("Sam", partner: partner)
        try await partner.sync()
        try await other.sync()
        #expect(other.state?.role == .partner)
        #expect(partner.state?.otherPartner?.name == "Alex")

        // Alex leaves: a roster "remove", then the other partner's phone moves the team on (Leaving).
        let otherID = try #require(other.state?.myId)
        try await other.client!.leave(plan: other.plan)
        #expect(other.state?.endReason == .left)
        try await partner.sync()
        #expect(partner.state?.epoch == 2)
        #expect(partner.state?.removal == nil)
        #expect(partner.state?.member(otherID) == nil)
        #expect(partner.state?.left.isEmpty == true)
        try await viewer.sync()
        #expect(viewer.state?.epoch == 2)
        #expect(viewer.state?.member(otherID) == nil)
    }

    @Test func aViewerWhoMissedTheNewSecretGetsItOverWifi() async throws {
        let (partner, _) = try await makePartner()
        let staying = try await join("Sam", partner: partner)
        let leaving = try await join("Lee", partner: partner)
        try await partner.sync()
        try await staying.sync()

        // Sam is away from the server while Lee is removed.
        try await partner.client!.removeMember(try #require(leaving.state?.myId), plan: partner.plan)
        #expect(partner.state?.epoch == 2)
        #expect(staying.state?.epoch == 1)

        // Over Wi-Fi Sam still announces the old epoch's tag, which the partner looks for (SRS R13.5c).
        let old = try #require(staying.client!.wifiKeys(plan: staying.plan))
        let partnerKeys = try #require(partner.client!.wifiKeys(plan: partner.plan))
        #expect(partnerKeys.lookFor[old.announce] == old.key)
        let (a, b) = MemoryStream.pair()
        async let samSide = {
            defer { b.close() }
            return try await WifiExchange(client: staying.client!).asServer(b, k: old.key, myTag: old.announce)
        }()
        let partnerOutcome = try await WifiExchange(client: partner.client!).asClient(a, k: old.key,
                                                                                    serverTag: old.announce)
        guard case .passedRekey = partnerOutcome else {
            Issue.record("Partner didn't pass the rekey on: \(partnerOutcome)")
            return
        }
        let moved = await staying.client!.finishWifi(try await samSide, plan: staying.plan)
        #expect(moved.movedEpoch)
        #expect(staying.state?.epoch == 2)

        // Back online, Sam carries on in the new mailbox.
        partner.setWeddingDate("2027-06-05")
        try await partner.sync()
        try await staying.sync()
        #expect(staying.weddingDate == "2027-06-05")
    }
}
