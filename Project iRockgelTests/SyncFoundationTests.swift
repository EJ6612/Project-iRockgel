//
//  SyncFoundationTests.swift
//  Project iRockgelTests
//

import Foundation
import Testing
@testable import Project_iRockgel

/// The groundwork of sharing (SRS R11): the sync protocol's cryptography,
/// which must give the same bytes as the Android app's (R11.6, R11.12),
/// choosing a server (R11.11) and roles (R11.1).
@MainActor
struct SyncFoundationTests {
    private func hex(_ text: String) -> Data {
        Data(stride(from: 0, to: text.count, by: 2).map {
            UInt8(text.dropFirst($0).prefix(2), radix: 16)!
        })
    }

    @Test func hkdfMatchesRFC5869() {
        // Test cases 1 and 3, as in the Android app's GroupCryptoTest.
        let ikm = hex(String(repeating: "0b", count: 22))
        #expect(GroupCrypto.hkdf(ikm: ikm, salt: hex("000102030405060708090a0b0c"),
                                 info: hex("f0f1f2f3f4f5f6f7f8f9"), length: 42)
                == hex("3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"))
        #expect(GroupCrypto.hkdf(ikm: ikm, salt: Data(count: 32), info: Data(), length: 42)
                == hex("8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"))
    }

    @Test func signsAndVerifies() throws {
        let key = GroupCrypto.newSigningKey()
        let message = Data("rockgel/msg/v1hello".utf8)
        let signature = try GroupCrypto.sign(privateKey: key.privateKey, message)
        #expect(GroupCrypto.verify(publicKey: key.publicKey, message, signature: signature))
        #expect(!GroupCrypto.verify(publicKey: key.publicKey, message + Data([0]), signature: signature))
    }

    @Test func sealsToOnePhone() throws {
        let phone = GroupCrypto.newAgreementKey()
        let other = GroupCrypto.newAgreementKey()
        let sealed = try GroupCrypto.seal(to: phone.publicKey, Data("welcome".utf8))
        #expect(try GroupCrypto.open(privateKey: phone.privateKey, publicKey: phone.publicKey, sealed) == Data("welcome".utf8))
        #expect(throws: (any Error).self) {
            try GroupCrypto.open(privateKey: other.privateKey, publicKey: other.publicKey, sealed)
        }
    }

    @Test func encryptsEnvelopes() throws {
        let groupSecret = GroupCrypto.randomBytes(32)
        let key = GroupCrypto.derive(groupSecret, "rockgel/group/encrypt")
        let aad = Data("rockgel/v1".utf8) + GroupCrypto.derive(groupSecret, "rockgel/group/mailbox")
        let body = try GroupCrypto.encrypt(key: key, Data("signed".utf8), aad: aad)
        #expect(body.first == GroupCrypto.format)
        #expect(try GroupCrypto.decrypt(key: key, body, aad: aad) == Data("signed".utf8))
        #expect(throws: GroupCrypto.ProtocolError.doesNotDecrypt) {
            try GroupCrypto.decrypt(key: key, body, aad: Data("other".utf8))
        }
    }

    @Test func base64URL() throws {
        #expect(GroupCrypto.b64(Data([0xFB, 0xFF])) == "-_8")
        #expect(try GroupCrypto.unb64("-_8") == Data([0xFB, 0xFF]))
        #expect(throws: GroupCrypto.ProtocolError.malformed) { try GroupCrypto.unb64("ab=c") }
    }

    @Test func serverAddresses() {
        #expect(RockgelServer.normalize("https://Rockgel.Example.com/") == "https://rockgel.example.com")
        #expect(RockgelServer.normalize("http://rockgel.example.com") == nil)
        #expect(RockgelServer.address(fromTyped: "rockgel.example.com") == "https://rockgel.example.com")
        #expect(RockgelServer.normalize("https://h.example/?a=1") == nil)
    }

    @Test func serverInfo() throws {
        let good = Data(#"{"service":"rockgel-server","apiVersion":2,"serverVersion":"0.2.45"}"#.utf8)
        #expect(try RockgelServer.checkInfo(good).serverVersion == "0.2.45")
        #expect(throws: RockgelServer.CheckProblem.incompatible) {
            try RockgelServer.checkInfo(Data(#"{"service":"rockgel-server","apiVersion":3}"#.utf8))
        }
        #expect(throws: RockgelServer.CheckProblem.notRockgel) {
            try RockgelServer.checkInfo(Data("<html></html>".utf8))
        }
    }

    @Test func onlyPartnersAndTheCoordinatorEdit() {
        #expect(TeamRole.allCases.filter(\.canEdit) == [.partner, .coordinator])
    }
}
