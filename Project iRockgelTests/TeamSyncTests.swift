//
//  TeamSyncTests.swift
//  Project iRockgelTests
//

import Foundation
import SwiftData
import Testing
@testable import Project_iRockgel

/// Server-first teams (SRS R11, R12): invite links, envelopes, the team
/// cloud, device certificates, the message formats Android reads, and the
/// plan's change records, which decide which change wins (R11.4e).
@MainActor
struct TeamSyncTests {
    // MARK: Invite links (R11.2b)

    @Test func inviteLinkRoundTripsInEveryForm() throws {
        let secret = InviteSecret.generate()
        let link = InviteLink(server: "https://rockgel.ej6612.dev", role: .coordinator, secret: secret)
        #expect(link.link.hasPrefix("https://rockgel.ej6612.dev/join#v2.coordinator."))
        let wrapped = stride(from: 0, to: link.link.count, by: 20).map {
            String(link.link.dropFirst($0).prefix(20))
        }.joined(separator: "\n")
        for form in [link.link, link.appLink, "  \(link.link)\n", wrapped] {
            let parsed = try #require(InviteLink.parse(form), "\(form)")
            #expect(parsed.server == "https://rockgel.ej6612.dev")
            #expect(parsed.role == .coordinator)
            #expect(parsed.needsAccount)
            #expect(parsed.secret == secret)
        }
        let withPath = try #require(InviteLink.parse("https://example.org/rockgel/join#v2.viewer."
                                                     + GroupCrypto.b64(secret.bytes)))
        #expect(withPath.server == "https://example.org/rockgel")
        #expect(!withPath.needsAccount)
        let wifi = try #require(InviteLink.parse(InviteLink(server: nil, role: .partner, secret: secret).link))
        #expect(wifi.server == nil)
    }

    @Test func inviteLinkRefusesOtherLinks() {
        let s = GroupCrypto.b64(InviteSecret.generate().bytes)
        for text in [
            "http://example.org/join#v2.partner.\(s)",
            "https://example.org/join#v1.\(s)",
            "https://example.org/join#v2.\(s)",
            "https://example.org/join#v2.boss.\(s)",
            "https://example.org/join#v2.partner.short",
            "https://example.org/other#v2.partner.\(s)",
            "https://example.org/join",
            "rockgel://join/v2?server=http%3A%2F%2Fexample.org&r=partner&s=\(s)",
            "rockgel://join/v2?server=https%3A%2F%2Fexample.org&s=\(s)",
            "rockgel://join/v1?server=https%3A%2F%2Fexample.org&s=\(s)",
            "rockgel://other?s=\(s)",
            "not a link"
        ] {
            #expect(InviteLink.parse(text) == nil, "\(text)")
        }
    }

    @Test func inviteCodeIsSixDigitsAndVaries() {
        let secret = InviteSecret.generate()
        let codes = Set((1...20).map { secret.code(Data("request \($0)".utf8)) })
        #expect(codes.allSatisfy { $0.count == 6 && $0.allSatisfy(\.isNumber) })
        #expect(codes.count > 15)
        #expect(secret.code(Data("same".utf8)) == secret.code(Data("same".utf8)))
    }

    // MARK: Envelopes and the team cloud (R11.6, R11.7)

    private func signer() -> (Signer, Data) {
        let key = GroupCrypto.newSigningKey()
        return (Signer(memberID: GroupKeys.newID(), deviceID: GroupKeys.newID(), signingKey: key.privateKey),
                key.publicKey)
    }

    @Test func envelopeOpensAndVerifiesOnlyOnItsMailbox() throws {
        let secret = GroupSecret(bytes: GroupKeys.newSecret())
        let (signer, publicKey) = signer()
        let body = try Envelopes.forMailbox(Data("hi".utf8), signer: signer, epoch: 3, mailboxID: secret.mailboxID,
                                            mailboxKey: secret.encryptKey)
        let opened = try Envelopes.openMailbox(body, mailboxID: secret.mailboxID, mailboxKey: secret.encryptKey)
        #expect(opened.inner == Data("hi".utf8))
        #expect(opened.epoch == 3)
        #expect(opened.fromID == signer.memberID)
        #expect(opened.verified(by: publicKey))
        #expect(!opened.verified(by: GroupCrypto.newSigningKey().publicKey))
        let other = GroupSecret(bytes: GroupKeys.newSecret())
        #expect(throws: GroupCrypto.ProtocolError.self) {
            try Envelopes.openMailbox(body, mailboxID: other.mailboxID, mailboxKey: secret.encryptKey)
        }
    }

    @Test func inboxEnvelopeIsSealedToItsOwner() throws {
        let owner = GroupCrypto.newAgreementKey()
        let inbox = InboxSecret(bytes: GroupKeys.newSecret())
        let (signer, publicKey) = signer()
        let body = try Envelopes.forInbox(Data("rekey".utf8), signer: signer, epoch: 1, inboxID: inbox.inboxID,
                                          recipientAgreementPub: owner.publicKey)
        let opened = try Envelopes.openInbox(body, inboxID: inbox.inboxID, agreementKey: owner.privateKey,
                                             agreementPub: owner.publicKey)
        #expect(opened.inner == Data("rekey".utf8))
        #expect(opened.verified(by: publicKey))
    }

    private func member(_ role: TeamRole, signingPub: Data, id: String) -> Member {
        Member(id: id, role: role, name: "A", signingPub: GroupCrypto.b64(signingPub),
               agreementPub: GroupCrypto.b64(GroupCrypto.newAgreementKey().publicKey),
               devices: [MemberDevice(id: id, signingPub: GroupCrypto.b64(signingPub))])
    }

    @Test func teamCloudOpensWithItsEpochAndChecksTheSigner() throws {
        let secret = GroupSecret(bytes: GroupKeys.newSecret())
        let key = GroupCrypto.newSigningKey()
        let id = GroupKeys.newID()
        let signer = Signer(memberID: id, deviceID: id, signingKey: key.privateKey)
        let partner = member(.partner, signingPub: key.publicKey, id: id)
        let snapshot = SnapshotPayload(group: GroupRecord(method: .server, server: "https://a.example", createdAt: 1),
                                       epoch: 2, roster: [partner],
                                       changes: [ItemChange(op: ItemChange.upsert, table: "events", key: "e1",
                                                            stamp: Stamp(5, 0, id), row: ["title": .string("Toast")]),
                                                 ItemChange(op: ItemChange.delete, table: "events", key: "e2",
                                                            stamp: Stamp(6, 0, id), row: nil)],
                                       weddingDate: WeddingDateValue(date: "2027-04-17", stamp: Stamp(7, 0, id)))
        let body = try TeamCloud.seal(snapshot, signer: signer, epoch: 2, secret: secret)
        #expect(try TeamCloud.epoch(of: body) == 2)
        let opened = try TeamCloud.open(body, secret: secret)
        #expect(opened.snapshot.items.count == 1)
        #expect(opened.snapshot.tombstones.count == 1)
        #expect(opened.snapshot.weddingDate?.date == "2027-04-17")
        #expect(opened.signedByEditor(in: [partner]))
        var viewer = partner
        viewer.role = .viewer
        #expect(!opened.signedByEditor(in: [viewer]))
        // The epoch outside the encryption can't be changed.
        var tampered = [UInt8](body)
        tampered[4] ^= 1
        #expect(throws: (any Error).self) { try TeamCloud.open(Data(tampered), secret: secret) }
    }

    @Test func deviceCertificateTiesTheDeviceToItsMember() throws {
        let identity = GroupCrypto.newSigningKey()
        let device = GroupCrypto.newSigningKey()
        let memberID = GroupKeys.newID()
        var entry = Member(id: memberID, role: .partner, name: "B", signingPub: GroupCrypto.b64(identity.publicKey),
                           agreementPub: GroupCrypto.b64(GroupCrypto.newAgreementKey().publicKey))
        let certified = try MemberDevice.certified(memberID: memberID, deviceID: GroupKeys.newID(),
                                                   signingPub: GroupCrypto.b64(device.publicKey),
                                                   identityKey: identity.privateKey, issued: 1)
        entry.devices = [certified]
        #expect(certified.isValid(for: entry))
        #expect(entry.deviceSigningKey(certified.id) == device.publicKey)
        // Someone else's identity key doesn't vouch for it.
        var other = entry
        other.signingPub = GroupCrypto.b64(GroupCrypto.newSigningKey().publicKey)
        #expect(!certified.isValid(for: other))
        // Nor does it vouch for another device id.
        var moved = certified
        moved.id = GroupKeys.newID()
        #expect(!moved.isValid(for: entry))
    }

    // MARK: Message formats (R11.12)

    @Test func readsAndroidsMessages() throws {
        // As Android's kotlinx.serialization writes them.
        let android = """
        {"type":"changes","changes":[{"op":"upsert","table":"events","key":"e1","stamp":[1765000000000,0,"AAAAAAAAAAAAAAAAAAAAAA"],\
        "row":{"id":"e1","title":"Ceremony","start":"2027-04-17T15:00","end":"2027-04-17T15:30","categoryId":"other",\
        "location":"","notes":""}},{"op":"delete","table":"vendors","key":"v1","stamp":[1765000000001,0,"AAAAAAAAAAAAAAAAAAAAAA"]}],\
        "weddingDate":{"date":"2027-04-17","stamp":[1765000000000,0,"AAAAAAAAAAAAAAAAAAAAAA"]}}
        """
        guard case .changes(let changes)? = try Payload.decode(Data(android.utf8)) else {
            Issue.record("Not changes")
            return
        }
        #expect(changes.changes.count == 2)
        #expect(changes.changes[0].stamp == Stamp(1_765_000_000_000, 0, "AAAAAAAAAAAAAAAAAAAAAA"))
        #expect(changes.changes[1].isDelete)
        #expect(changes.weddingDate?.date == "2027-04-17")

        // A type this app doesn't know is skipped; broken JSON isn't.
        #expect(try Payload.decode(Data(#"{"type":"vendor-view","x":1}"#.utf8)) == nil)
        #expect(throws: GroupCrypto.ProtocolError.self) { try Payload.decode(Data("nope".utf8)) }
    }

    @Test func writesTheTypeAndLeavesOutMissingFields() throws {
        let payload = Payload.invite(InvitePayload(state: InvitePayload.open, id: "i", role: .viewer, expiresAt: 9))
        let object = try JSONDecoder().decode([String: JSONValue].self, from: payload.encoded())
        #expect(object["type"] == .string("invite"))
        #expect(object["role"] == .string("viewer"))
        #expect(object["vendorId"] == nil)
        #expect(try Payload.decode(payload.encoded()) == payload)

        let device = MemberDevice(id: "d", signingPub: "k")
        let remove = RosterPayload.deviceRemove(memberID: "m", deviceID: "d")
        #expect(remove.memberID == "m")
        #expect(remove.removedDeviceID == "d")
        let add = try RosterPayload.deviceAdd(memberID: "m", device: device)
        #expect(add.addedDevice == device)
    }

    @Test func keyringKeepsWhatItDoesntKnow() throws {
        var keyring = Keyring.generate()
        var fields = keyring.fields
        fields["teams"] = .array([.object(["server": .string("https://a.example"), "memberId": .string("m"),
                                           "epoch": .number(1), "role": .string("partner"),
                                           "group": .object(["method": .string("server"), "createdAt": .number(1)]),
                                           "vendorSecrets": .object(["v": .string("kept")])])])
        keyring = Keyring(fields: fields)
        let team = try #require(keyring.team(server: "https://a.example", memberID: "m"))
        var next = team
        next.epoch = 2
        next.secret = "s2"
        let updated = keyring.with(next)
        let stored = try #require(updated.teams.first?.objectValue)
        #expect(stored["vendorSecrets"] == .object(["v": .string("kept")]))
        #expect(updated.team(server: "https://a.example", memberID: "m")?.epoch == 2)
        // An older epoch doesn't replace a newer one.
        #expect(updated.with(team).team(server: "https://a.example", memberID: "m")?.epoch == 2)
        #expect(updated.without(server: "https://a.example", memberID: "m").teams.isEmpty)
    }

    // MARK: The plan's change records (R11.4e)

    private func makePlan(_ clock: Int64 = 1_000, device: String = GroupKeys.newID()) throws -> (PlanSync, ModelContainer) {
        let container = try ModelContainer(for: AppModelContainer.schema,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let defaults = UserDefaults(suiteName: "team-tests-\(UUID().uuidString)")!
        defaults.set(device, forKey: "sync_device_id")
        container.mainContext.insert(EventCategory(style: .otherDefault))
        try container.mainContext.save()
        let plan = PlanSync(container: container, defaults: defaults, file: nil)
        var time = clock
        plan.now = {
            time += 1
            return time
        }
        return (plan, container)
    }

    @Test func recordsEditsAndDeletionsOnce() throws {
        let (plan, container) = try makePlan()
        let context = container.mainContext
        let event = Event(title: "Ceremony", start: Date(), end: Date())
        context.insert(event)
        try context.save()

        let first = plan.localChanges(afterSeq: 0)
        let key = BackupID.text(event.id)
        let change = try #require(first.changes.first { $0.table == "events" && $0.key == key })
        #expect(change.row?["title"] == .string("Ceremony"))
        #expect(change.stamp.deviceId == plan.deviceID)
        // Nothing new: nothing more to send.
        #expect(plan.localChanges(afterSeq: first.upToSeq).changes.isEmpty)

        event.title = "Vows"
        try context.save()
        let second = plan.localChanges(afterSeq: first.upToSeq)
        #expect(second.changes.count == 1)
        #expect(second.changes[0].stamp > change.stamp)

        context.delete(event)
        try context.save()
        let third = plan.localChanges(afterSeq: second.upToSeq)
        #expect(third.changes.map(\.op) == [ItemChange.delete])
        #expect(plan.snapshot().changes.contains { $0.key == key && $0.isDelete })
    }

    @Test func theNewerChangeWinsEitherWay() throws {
        let (alice, aliceStore) = try makePlan(1_000)
        let (bob, bobStore) = try makePlan(5_000)
        let event = Event(title: "Dinner", start: Date(), end: Date())
        aliceStore.mainContext.insert(event)
        try aliceStore.mainContext.save()

        // Bob gets Alice's plan.
        #expect(bob.apply(alice.snapshot().changes, weddingDate: nil) > 0)
        let bobsEvent = try #require(try bobStore.mainContext.fetch(FetchDescriptor<Event>()).first)
        #expect(bobsEvent.title == "Dinner")
        // Applying the same again changes nothing, and Bob has nothing of his own to send.
        #expect(bob.apply(alice.snapshot().changes, weddingDate: nil) == 0)
        #expect(bob.localChanges(afterSeq: 0).changes.allSatisfy { $0.stamp.deviceId != bob.deviceID
                                                                    || $0.table == "categories" })

        // Bob edits later (his clock is ahead): Alice takes his version, and an older one of hers is refused.
        bobsEvent.title = "Late dinner"
        try bobStore.mainContext.save()
        let bobs = bob.localChanges(afterSeq: 0).changes.filter { $0.table == "events" }
        #expect(alice.apply(bobs, weddingDate: nil) == 1)
        #expect(event.title == "Late dinner")
        var stale = bobs[0]
        stale.stamp = Stamp(1, 0, alice.deviceID)
        stale.row?["title"] = .string("Old")
        #expect(alice.apply([stale], weddingDate: nil) == 0)
        #expect(event.title == "Late dinner")

        // Alice's own next edit is stamped after Bob's, even with her clock behind.
        event.title = "Supper"
        try aliceStore.mainContext.save()
        let alices = alice.localChanges(afterSeq: 0).changes.filter { $0.table == "events" }
        #expect(alices.allSatisfy { $0.stamp > bobs[0].stamp })
    }

    @Test func appliesLinksDatesAndDeletesInOrder() throws {
        let (alice, aliceStore) = try makePlan()
        let (bob, bobStore) = try makePlan()
        let context = aliceStore.mainContext
        let event = Event(title: "Ceremony", start: Date(), end: Date())
        let vendor = Vendor(name: "Florist")
        let checklist = Checklist(title: "Kit")
        for model in [event, vendor, checklist] as [any PersistentModel] { context.insert(model) }
        checklist.addItem(titled: "Pins")
        checklist.dueDayText = "2027-04-10"
        checklist.dueTimeMinutes = 9 * 60
        event.vendors = [vendor]
        event.checklists = [checklist]
        checklist.vendors = [vendor]
        try context.save()

        // Children may come before parents: they're saved parents first.
        bob.apply(alice.snapshot().changes.reversed(), weddingDate: WeddingDateValue(date: "2027-04-17",
                                                                                      stamp: Stamp(9, 0, alice.deviceID)))
        let bobEvent = try #require(try bobStore.mainContext.fetch(FetchDescriptor<Event>()).first)
        #expect(bobEvent.vendors.map(\.name) == ["Florist"])
        #expect(bobEvent.checklists.first?.items.map(\.title) == ["Pins"])
        #expect(bobEvent.checklists.first?.dueDayText == "2027-04-10")
        #expect(bobEvent.checklists.first?.vendors.count == 1)
        #expect(bob.defaults.string(forKey: StorageKeys.weddingDate) == "2027-04-17")

        // Alice deletes the vendor: its links go too, on both phones, and
        // Bob doesn't send the links' removal back as his own.
        VendorStore.delete(vendor, in: context)
        let deletes = alice.localChanges(afterSeq: 0).changes.filter(\.isDelete)
        #expect(Set(deletes.map(\.table)) == ["vendors", "event_vendor_cross_ref", "vendor_checklist_cross_ref"])
        bob.apply(deletes, weddingDate: nil)
        #expect(try bobStore.mainContext.fetch(FetchDescriptor<Vendor>()).isEmpty)
        #expect(bobEvent.vendors.isEmpty)
        #expect(bob.localChanges(afterSeq: 0).changes.allSatisfy { $0.stamp.deviceId != bob.deviceID
                                                                    || $0.table == "categories" })
    }

    @Test func theTeamsWeddingDateWinsWhenJoining() throws {
        let (joiner, _) = try makePlan(9_000_000)
        joiner.defaults.set("2026-01-01", forKey: StorageKeys.weddingDate)
        joiner.prepareForJoining()
        joiner.apply([], weddingDate: WeddingDateValue(date: "2027-04-17", stamp: Stamp(5, 0, "x")))
        #expect(joiner.defaults.string(forKey: StorageKeys.weddingDate) == "2027-04-17")
        // An older date than the one here doesn't replace it.
        joiner.apply([], weddingDate: WeddingDateValue(date: "2025-01-01", stamp: Stamp(4, 0, "x")))
        #expect(joiner.defaults.string(forKey: StorageKeys.weddingDate) == "2027-04-17")
    }

    @Test func chunksLargeBatches() {
        let row: [String: JSONValue] = ["notes": .string(String(repeating: "x", count: 600_000))]
        let changes = (0..<7).map {
            ItemChange(op: ItemChange.upsert, table: "events", key: "e\($0)", stamp: Stamp(1, 0, "d"), row: row)
        }
        let parts = GroupClient.chunk(changes)
        #expect(parts.count > 1)
        #expect(parts.flatMap { $0 }.count == 7)
    }

    // MARK: Removing, earlier secrets and restoring (R11.6f, R11.7f, R11.7g)

    @Test func keyringKeepsAPartnersEarlierSecrets() throws {
        // As Android writes a team after a new epoch.
        let android = """
        {"teams":[{"group":{"method":"server","createdAt":1},"server":"https://a.example","role":"partner",\
        "memberId":"m","secret":"s2","epoch":2,"earlierSecrets":[{"epoch":1,"secret":"s1","roster":[]}],\
        "vendorSecrets":{}}]}
        """
        let keyring = Keyring(fields: try JSONDecoder().decode([String: JSONValue].self, from: Data(android.utf8)))
        let team = try #require(keyring.team(server: "https://a.example", memberID: "m"))
        #expect(team.earlierSecrets == [EarlierSecret(epoch: 1, secret: "s1", roster: [])])

        // Earlier secrets it can't read don't cost the team.
        var fields = keyring.fields
        var object = try #require(keyring.teams.first?.objectValue)
        object["earlierSecrets"] = .array([.string("broken")])
        fields["teams"] = .array([.object(object)])
        #expect(Keyring(fields: fields).team(server: "https://a.example", memberID: "m")?.epoch == 2)
    }

    @Test func onlyAPartnerKeepsEarlierSecretsInTheKeyring() throws {
        var state = try makeState(role: .partner)
        state.earlierSecrets = [EarlierSecret(epoch: 1, secret: "s1", roster: [])]
        #expect(state.keyringTeam.earlierSecrets?.count == 1)
        state.role = .coordinator
        #expect(state.keyringTeam.earlierSecrets?.isEmpty == true)
    }

    @Test func aTeamSavedBeforeRemovalStillLoads() throws {
        var state = try makeState(role: .partner)
        state.removal = PendingRemoval(removed: ["x"], oldSecret: "o", secret: "n", epoch: 2, roster: [],
                                       readers: ["m": ["d": "r"]])
        state.syncExtended = true
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(GroupState.self, from: data) == state)

        // Without the fields added since.
        var object = try JSONDecoder().decode([String: JSONValue].self, from: data)
        for key in ["removal", "earlierSecrets", "earlierCheckedAt", "rekeyBundle", "syncExtended"] { object[key] = nil }
        let old = try JSONDecoder().decode(GroupState.self, from: try JSONEncoder().encode(object))
        #expect(old.removal == nil)
        #expect(old.syncExtended == nil)
        #expect(old.myId == state.myId)
    }

    @Test func restoringStampsEverythingNewerAndKeepsTombstones() {
        let device = "restorer"
        let old = Stamp(100, 0, "a")
        let row: [String: JSONValue] = ["title": .string("Old")]
        // Now: e1 changed, e2 added since the backup, e3 deleted before the backup.
        let current = LocalChanges(changes: [
            ItemChange(op: ItemChange.upsert, table: "events", key: "e1", stamp: Stamp(500, 0, "a"), row: ["title": .string("New")]),
            ItemChange(op: ItemChange.upsert, table: "events", key: "e2", stamp: Stamp(600, 0, "a"), row: row),
            ItemChange(op: ItemChange.delete, table: "events", key: "e3", stamp: Stamp(700, 0, "a"), row: nil)
        ], weddingDate: WeddingDateValue(date: "2027-05-01", stamp: Stamp(800, 0, "a")), upToSeq: 3)
        let backup = SnapshotPayload(group: GroupRecord(method: .server, server: nil, createdAt: 1), epoch: 1, roster: [], changes: [
            ItemChange(op: ItemChange.upsert, table: "events", key: "e1", stamp: old, row: row)
        ], weddingDate: WeddingDateValue(date: "2027-04-17", stamp: old))

        let result = GroupClient.restoredPlan(current: current, backup: backup, now: 50, deviceID: device)
        let fresh = Stamp(801, 0, device)
        #expect(result.changes.allSatisfy { $0.stamp == fresh })
        #expect(result.changes.first { $0.key == "e1" }?.row == row)
        #expect(result.changes.first { $0.key == "e2" }?.isDelete == true)
        #expect(result.changes.contains { $0.key == "e3" } == false)
        #expect(result.kept.map(\.key) == ["e3"])
        #expect(result.kept.first?.stamp == Stamp(700, 0, "a"))
        #expect(result.weddingDate == WeddingDateValue(date: "2027-04-17", stamp: fresh))
    }

    // MARK: Sync ends after the wedding (R11.4f)

    @Test func syncStopsAtTheEndOfThe15thDay() throws {
        // The protocol's example: a wedding on 17 April 2027 syncs until the end of Sunday 2 May.
        let calendar = Calendar(identifier: .gregorian)
        let last = try #require(SyncEnd.lastDay(wedding: "2027-04-17", extended: false))
        #expect(DayText.text(from: last) == "2027-05-02")
        #expect(DayText.text(from: try #require(SyncEnd.lastDay(wedding: "2027-04-17", extended: true))) == "2027-06-01")
        let stops = try #require(SyncEnd.stopsAt(wedding: "2027-04-17", extended: false))
        #expect(!SyncEnd.hasEnded(wedding: "2027-04-17", extended: false, now: stops.addingTimeInterval(-1)))
        #expect(SyncEnd.hasEnded(wedding: "2027-04-17", extended: false, now: stops))
        #expect(!SyncEnd.hasEnded(wedding: "2027-04-17", extended: true, now: stops))
        #expect(!SyncEnd.hasEnded(wedding: nil, extended: false, now: .distantFuture))
        #expect(SyncEnd.daysLeft(wedding: "2027-04-17", extended: false, now: last) == 0)

        // Reminders on the 1st, 8th, 12th, 14th and 15th days after the wedding.
        let days = SyncEnd.reminders(wedding: "2027-04-17", extended: false).map { DayText.text(from: $0.date) }
        #expect(days == ["2027-04-18", "2027-04-25", "2027-04-29", "2027-05-01", "2027-05-02"])
        let firstReminder = try #require(SyncEnd.reminders(wedding: "2027-04-17", extended: false).first)
        #expect(firstReminder.daysLeft == 14)
        #expect(calendar.component(.hour, from: firstReminder.date) == SyncEnd.reminderHour)
    }

    private func makeState(role: TeamRole) throws -> GroupState {
        GroupState(group: GroupRecord(method: .server, server: "https://a.example", createdAt: 1), myId: "m",
                   deviceId: "d", role: role, signingPrivate: "", signingPublic: "", agreementPrivate: "",
                   agreementPublic: "", deviceSigningPrivate: "", deviceSigningPublic: "", accountId: "acc",
                   deviceSecret: "", inboxSecret: "", groupSecret: "g")
    }
}
