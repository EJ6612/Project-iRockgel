//
//  Envelopes.swift
//  Project iRockgel
//

import Foundation

/// Who signs a message: a member's device, with that device's signing key.
nonisolated struct Signer: Sendable {
    let memberID: String
    let deviceID: String
    /// PKCS#8 DER.
    let signingKey: Data
}

/// The signed part of an envelope or team cloud.
nonisolated private struct SignedBody: Codable {
    var from: String
    var device: String
    var epoch: Int
    var payload: String
    var sig: String
}

/// Every message on a mailbox is an envelope (docs/sync-protocol.md, "Envelopes"):
///
/// ```
/// inner  = JSON payload
/// signed = JSON { from, device, epoch, payload: b64(inner),
///                 sig: b64(ECDSA(device key, "rockgel/msg/v1" || mailboxId || inner)) }
/// body   = 0x01 || nonce || AES-GCM(mailboxKey, signed, aad = "rockgel/v1" || mailboxId)
/// ```
///
/// Messages to a personal inbox are sealed to its owner instead. The
/// signature covers the exact `inner` bytes, so the same body can be passed
/// on unchanged over Wi-Fi (SRS R13.4b).
nonisolated enum Envelopes {
    private static let signLabel = Data("rockgel/msg/v1".utf8)
    private static let aadLabel = Data("rockgel/v1".utf8)

    static func sign(_ inner: Data, signer: Signer, epoch: Int, mailboxID: Data) throws -> Data {
        let signature = try GroupCrypto.sign(privateKey: signer.signingKey, signLabel + mailboxID + inner)
        return try GroupJSON.encode(SignedBody(from: signer.memberID, device: signer.deviceID, epoch: epoch,
                                               payload: GroupCrypto.b64(inner), sig: GroupCrypto.b64(signature)))
    }

    /// An envelope for a shared mailbox (the group's or a vendor's).
    static func forMailbox(_ inner: Data, signer: Signer, epoch: Int, mailboxID: Data, mailboxKey: Data) throws -> Data {
        try GroupCrypto.encrypt(key: mailboxKey, sign(inner, signer: signer, epoch: epoch, mailboxID: mailboxID),
                                aad: aadLabel + mailboxID)
    }

    /// An envelope for one member's inbox, sealed to their identity agreement key.
    static func forInbox(_ inner: Data, signer: Signer, epoch: Int, inboxID: Data, recipientAgreementPub: Data) throws -> Data {
        try GroupCrypto.seal(to: recipientAgreementPub, sign(inner, signer: signer, epoch: epoch, mailboxID: inboxID))
    }

    /// - Throws: `GroupCrypto.ProtocolError` if it doesn't decrypt or isn't an envelope.
    static func openMailbox(_ body: Data, mailboxID: Data, mailboxKey: Data) throws -> OpenedEnvelope {
        try parse(GroupCrypto.decrypt(key: mailboxKey, body, aad: aadLabel + mailboxID), mailboxID: mailboxID)
    }

    static func openInbox(_ body: Data, inboxID: Data, agreementKey: Data, agreementPub: Data) throws -> OpenedEnvelope {
        try parse(GroupCrypto.open(privateKey: agreementKey, publicKey: agreementPub, body), mailboxID: inboxID)
    }

    private static func parse(_ signed: Data, mailboxID: Data) throws -> OpenedEnvelope {
        let envelope = try GroupJSON.decode(signed, as: SignedBody.self)
        let inner = try GroupCrypto.unb64(envelope.payload)
        return OpenedEnvelope(
            fromID: GroupCrypto.b64(try GroupCrypto.unb64(envelope.from, length: GroupKeys.idBytes)),
            deviceID: GroupCrypto.b64(try GroupCrypto.unb64(envelope.device, length: GroupKeys.idBytes)),
            epoch: envelope.epoch,
            inner: inner,
            signedData: signLabel + mailboxID + inner,
            signature: try GroupCrypto.unb64(envelope.sig)
        )
    }
}

/// An envelope that decrypted. Not yet trusted: check `verified(by:)` first.
nonisolated struct OpenedEnvelope: Sendable {
    let fromID: String
    let deviceID: String
    let epoch: Int
    let inner: Data
    let signedData: Data
    let signature: Data

    func verified(by signingPub: Data) -> Bool {
        GroupCrypto.verify(publicKey: signingPub, signedData, signature: signature)
    }
}

/// The team cloud's format (docs/sync-protocol.md, "The team cloud"; SRS R11.7):
///
/// ```
/// inner  = the snapshot payload
/// signed = JSON { from, device, epoch, payload: b64(inner),
///                 sig: b64(ECDSA(device key, "rockgel/cloud/v1" || epoch || inner)) }
/// body   = 0x01 || epoch || nonce || AES-GCM(cloudKey, signed, aad = "rockgel/cloud/v1" || epoch)
/// ```
///
/// `epoch` is 4 bytes, big-endian, outside the encryption, so a device can
/// tell which group secret opens a copy.
nonisolated enum TeamCloud {
    private static let label = Data("rockgel/cloud/v1".utf8)
    private static let headerBytes = 5

    static func seal(_ snapshot: SnapshotPayload, signer: Signer, epoch: Int, secret: GroupSecret) throws -> Data {
        let inner = try Payload.snapshot(snapshot).encoded()
        let epochBytes = Self.epochBytes(epoch)
        let signature = try GroupCrypto.sign(privateKey: signer.signingKey, label + epochBytes + inner)
        let signed = try GroupJSON.encode(SignedBody(from: signer.memberID, device: signer.deviceID, epoch: epoch,
                                                     payload: GroupCrypto.b64(inner), sig: GroupCrypto.b64(signature)))
        // encrypt gives 0x01 || nonce || ciphertext: the epoch goes after the format byte.
        let sealed = try GroupCrypto.encrypt(key: secret.cloudKey, signed, aad: label + epochBytes)
        return sealed.prefix(1) + epochBytes + sealed.dropFirst()
    }

    /// The epoch a copy is encrypted for, read without opening it.
    static func epoch(of body: Data) throws -> Int {
        let bytes = [UInt8](body)
        guard let first = bytes.first else { throw GroupCrypto.ProtocolError.malformed }
        guard first == GroupCrypto.format else { throw GroupCrypto.ProtocolError.unknownFormat }
        guard bytes.count >= headerBytes else { throw GroupCrypto.ProtocolError.malformed }
        let epoch = UInt32(bytes[1]) << 24 | UInt32(bytes[2]) << 16 | UInt32(bytes[3]) << 8 | UInt32(bytes[4])
        guard epoch >= 1, epoch <= Int32.max else { throw GroupCrypto.ProtocolError.malformed }
        return Int(epoch)
    }

    /// An opened copy; its signature is checked by `signedByEditor(in:)`.
    struct Opened: Sendable {
        let fromID: String
        let deviceID: String
        let epoch: Int
        let snapshot: SnapshotPayload
        let signedData: Data
        let signature: Data

        /// True if a partner's or the coordinator's device in `roster` signed it (SRS R11.6e).
        func signedByEditor(in roster: [Member]) -> Bool {
            guard let sender = roster.first(where: { $0.id == fromID }), sender.role.canEdit,
                  let key = sender.deviceSigningKey(deviceID)
            else { return false }
            return GroupCrypto.verify(publicKey: key, signedData, signature: signature)
        }
    }

    /// Decrypts a copy with the group secret of its epoch.
    static func open(_ body: Data, secret: GroupSecret) throws -> Opened {
        let epoch = try Self.epoch(of: body)
        let epochBytes = Self.epochBytes(epoch)
        let sealed = body.prefix(1) + body.dropFirst(headerBytes)
        let signed = try GroupJSON.decode(GroupCrypto.decrypt(key: secret.cloudKey, Data(sealed), aad: label + epochBytes),
                                          as: SignedBody.self)
        guard signed.epoch == epoch else { throw GroupCrypto.ProtocolError.malformed }
        let inner = try GroupCrypto.unb64(signed.payload)
        guard case .snapshot(let snapshot)? = try Payload.decode(inner), snapshot.epoch == epoch else {
            throw GroupCrypto.ProtocolError.malformed
        }
        return Opened(
            fromID: GroupCrypto.b64(try GroupCrypto.unb64(signed.from, length: GroupKeys.idBytes)),
            deviceID: GroupCrypto.b64(try GroupCrypto.unb64(signed.device, length: GroupKeys.idBytes)),
            epoch: epoch, snapshot: snapshot, signedData: label + epochBytes + inner,
            signature: try GroupCrypto.unb64(signed.sig)
        )
    }

    private static func epochBytes(_ epoch: Int) -> Data {
        let value = UInt32(epoch)
        return Data([UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)])
    }
}
