//
//  AccountTests.swift
//  Project iRockgelTests
//

import Foundation
import Testing
@testable import Project_iRockgel

/// Accounts (SRS R12): the keys made from the password and recovery code,
/// which must be the same bytes the Android app and the web portal make
/// (R12.3, R12.9), proof of work (R12.2c), the username and password rules
/// (R12.2a), and the keyring (R12.3b).
@MainActor
struct AccountTests {
    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }

    @Test func passwordAndRecoveryKeysMatchTheAPI() {
        // Worked out separately from docs/cloud-api.md, with 1,000 rounds
        // in place of 600,000. "e" and a combining accent checks NFC.
        let keys = AccountCrypto.passwordKeys(username: "SamR", password: "Cafe\u{301} au lait twice", iterations: 1000)
        #expect(keys.login == hex("92755e06ce50e5d3eb73c467d07842443736e533f3839a00dc6925ec5d8babdb"))
        #expect(keys.unlock == hex("bffbaa30b3fa3acceca199454084753e3e0712630d85872a66e7c9f5b70c59d4"))
        #expect(AccountCrypto.passwordKeys(username: "samr", password: "Caf\u{e9} au lait twice", iterations: 1000) == keys)

        let recovery = AccountCrypto.recoveryKeys(username: "SamR", code: "abcd efgh-jklm npqr stuv wxyz", iterations: 1000)
        #expect(recovery.login == hex("ad6cb5aa62837e57e569fa85657b1d45fb49a57ece801103191f2bc963549fa6"))
        #expect(recovery.unlock == hex("b7edce454fd56e70159bbb97d6eabd6e355708f57426116a4d28b102b1018ad0"))
    }

    @Test func proofOfWork() throws {
        #expect(try AccountCrypto.solveProofOfWork(challenge: Data(0..<16), bits: 12) == Data([0, 0, 0, 0, 0, 0, 0, 183]))
        #expect(throws: CancellationError.self) {
            try AccountCrypto.solveProofOfWork(challenge: Data(0..<16), bits: 40) { true }
        }
        #expect(AccountCrypto.leadingZeroBits(Data([0, 0x10])) == 11)
    }

    @Test func usernamesAndPasswords() {
        #expect(AccountCrypto.isValidUsername("SamR"))
        #expect(AccountCrypto.isValidUsername("sam_r_2026"))
        #expect(!AccountCrypto.isValidUsername("sr"))
        #expect(!AccountCrypto.isValidUsername("sam r"))
        #expect(!AccountCrypto.isValidUsername("sámr"))
        #expect(!AccountCrypto.isValidUsername(String(repeating: "a", count: 31)))

        // The SRS success measure's refused passwords.
        #expect(AccountCrypto.passwordProblem(username: "SamR", password: "password123") == .tooCommon)
        #expect(AccountCrypto.passwordProblem(username: "SamR", password: "8chars!!") == .tooShort)
        #expect(AccountCrypto.passwordProblem(username: "SamR", password: "samr is me 2026") == .tooCommon)
        #expect(AccountCrypto.passwordProblem(username: "SamR", password: "orange kettle river") == nil)
    }

    @Test func deviceNamesFitTheServer() {
        #expect(NewDevice.cleanName("  Sam's iPhone\n") == "Sam's iPhone")
        #expect(NewDevice.cleanName("a\u{7}b") == "ab")
        // A family emoji is one character but 7 scalars, and the server
        // allows 40 scalars.
        let family = "👨‍👩‍👧‍👦"
        #expect(NewDevice.cleanName(String(repeating: family, count: 6)) == String(repeating: family, count: 5))
        #expect(NewDevice.cleanName(String(repeating: "x", count: 50)).count == 40)
    }

    @Test func keyringKeepsWhatItDoesNotKnow() throws {
        var fields = Keyring.generate().fields
        fields["future"] = .object(["n": .number(3), "list": .array([.string("x"), .bool(true), .null])])
        let keyring = Keyring(fields: fields)
        #expect(keyring.identity != nil)
        #expect(keyring.inboxSecret != nil)

        let key = GroupCrypto.randomBytes(32)
        let sealed = try AccountCrypto.sealKeyring(accountKey: key, keyring)
        #expect(try AccountCrypto.openKeyring(accountKey: key, sealed) == keyring)
        #expect(throws: (any Error).self) {
            try AccountCrypto.openKeyring(accountKey: GroupCrypto.randomBytes(32), sealed)
        }
    }

    @Test func accountKeyWraps() throws {
        let keys = AccountCrypto.passwordKeys(username: "u_1", password: "orange kettle river", iterations: 1000)
        let accountKey = GroupCrypto.randomBytes(32)
        let wrapped = try AccountCrypto.wrapByPassword(unlock: keys.unlock, accountKey: accountKey)
        #expect(try AccountCrypto.unwrapByPassword(unlock: keys.unlock, wrapped: wrapped) == accountKey)
        #expect(throws: (any Error).self) {
            try AccountCrypto.unwrapByRecovery(unlock: keys.unlock, wrapped: wrapped)
        }
    }

    @Test func portalAndPoliciesStayOnTheServer() {
        let server = "https://rockgel.example.com"
        func info(portal: String?, privacy: String? = nil) -> RockgelServer.Info {
            RockgelServer.Info(service: "rockgel-server", apiVersion: 2, privacyPolicy: privacy, portal: portal)
        }
        #expect(RockgelServer.portal(of: server, info: nil) == server + "/account")
        #expect(RockgelServer.portal(of: server, info: info(portal: server + "/account")) == server + "/account")
        #expect(RockgelServer.portal(of: server, info: info(portal: "https://elsewhere.example/account")) == server + "/account")
        #expect(RockgelServer.portal(of: server, info: info(portal: server + ".evil.example/account")) == server + "/account")
        #expect(RockgelServer.policies(of: server, info: info(portal: nil, privacy: "http://plain.example")).privacy
                == server + "/privacy")
    }

    // A reinstalled phone loses UserDefaults but keeps the Keychain, with the
    // account and team that know it by its id: changes stamped with a new id
    // would be dropped by the team as not this phone's own (SRS R11.6e).
    @Test func aReinstalledPhoneKeepsItsDeviceID() {
        let kept = GroupCrypto.b64(Data(repeating: 1, count: 16))
        let account = GroupCrypto.b64(Data(repeating: 2, count: 16))
        let team = GroupCrypto.b64(Data(repeating: 3, count: 16))
        let saved = GroupCrypto.b64(Data(repeating: 4, count: 16))
        #expect(DeviceIdentity.choose(kept: kept, account: account, team: team, saved: saved) == kept)
        #expect(DeviceIdentity.choose(kept: nil, account: account, team: team, saved: saved) == account)
        #expect(DeviceIdentity.choose(kept: "not an id", account: nil, team: team, saved: saved) == team)
        #expect(DeviceIdentity.choose(kept: nil, account: nil, team: nil, saved: saved) == saved)
        let made = DeviceIdentity.choose(kept: nil, account: nil, team: nil, saved: nil)
        #expect((try? GroupCrypto.unb64(made, length: 16)) != nil)
        #expect(made != DeviceIdentity.choose(kept: nil, account: nil, team: nil, saved: nil))
    }

    @Test func serverTimes() {
        #expect(ServerTime.day("2026-12-20") != nil)
        #expect(ServerTime.day("2026-12-20T23:59:00Z") == ServerTime.day("2026-12-20"))
        #expect(ServerTime.time("2026-12-20T10:00:00Z") != nil)
        #expect(ServerTime.time("yesterday") == nil)
    }
}
