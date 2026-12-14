//
//  Envelopes.swift
//  Project iRockgel
//

import Foundation

/// Every message on a mailbox is an envelope (docs/sync-protocol.md,
/// "Envelopes"):
///
/// ```
/// inner  = JSON payload
/// signed = JSON { from, device, epoch, payload: base64url(inner),
///                 sig: base64url(ECDSA(device signing key, "rockgel/msg/v1" || mailboxId || inner)) }
/// body   = 0x01 || nonce || AES-GCM(mailboxKey, nonce, signed, aad = "rockgel/v1" || mailboxId)
/// ```
///
/// Messages to a personal inbox are sealed to the inbox owner instead. The
/// signature covers the exact `inner` bytes, so the apps never need to make
/// identical JSON.
nonisolated enum Envelopes {
    private static let signLabel = Data("rockgel/msg/v1".utf8)
    private static let aadLabel = Data("rockgel/v1".utf8)

    private struct Signed: Codable {
        var from: String
        var device: String
        var epoch: Int
        var payload: String
        var sig: String
    }

    /// Who signs: a member's device, with that device's signing key.
    struct Signer {
        let memberID: Data
        let deviceID: Data
        let signingPrivateDER: Data
    }

    /// Signs `inner` as `signer` for `mailboxID`: the `signed` bytes.
    static func sign(_ inner: Data, signer: Signer, epoch: Int, mailboxID: Data) throws -> Data {
        let signature = try GroupCrypto.sign(privateDER: signer.signingPrivateDER, data: signLabel + mailboxID + inner)
        return try GroupJSON.encode(Signed(
            from: GroupCrypto.b64(signer.memberID),
            device: GroupCrypto.b64(signer.deviceID),
            epoch: epoch,
            payload: GroupCrypto.b64(inner),
            sig: GroupCrypto.b64(signature)
        ))
    }

    /// An envelope for a shared mailbox (the group's or a vendor's).
    static func forMailbox(_ inner: Data, signer: Signer, epoch: Int, mailboxID: Data, mailboxKey: Data) throws -> Data {
        try GroupCrypto.encrypt(
            key: mailboxKey, plaintext: sign(inner, signer: signer, epoch: epoch, mailboxID: mailboxID),
            aad: aadLabel + mailboxID
        )
    }

    /// An envelope for one member's personal inbox, sealed to their identity agreement key.
    static func forInbox(_ inner: Data, signer: Signer, epoch: Int, inboxID: Data, recipientAgreementPub: Data) throws -> Data {
        try GroupCrypto.seal(
            recipientPublicDER: recipientAgreementPub,
            plaintext: sign(inner, signer: signer, epoch: epoch, mailboxID: inboxID)
        )
    }

    /// - Throws: `GroupProtocolError` if `body` doesn't decrypt or isn't an envelope.
    static func openMailbox(_ body: Data, mailboxID: Data, mailboxKey: Data) throws -> OpenedEnvelope {
        try parse(GroupCrypto.decrypt(key: mailboxKey, sealed: body, aad: aadLabel + mailboxID), mailboxID: mailboxID)
    }

    /// Opens an envelope sent to this phone's inbox.
    static func openInbox(_ body: Data, inboxID: Data, agreementPrivateDER: Data, agreementPub: Data) throws -> OpenedEnvelope {
        try parse(GroupCrypto.open(privateDER: agreementPrivateDER, publicDER: agreementPub, sealed: body), mailboxID: inboxID)
    }

    private static func parse(_ signed: Data, mailboxID: Data) throws -> OpenedEnvelope {
        let envelope = try GroupJSON.decode(Signed.self, from: signed)
        return OpenedEnvelope(
            from: try GroupCrypto.unb64(envelope.from, length: idBytes),
            device: try GroupCrypto.unb64(envelope.device, length: idBytes),
            epoch: envelope.epoch,
            inner: try GroupCrypto.unb64(envelope.payload),
            signature: try GroupCrypto.unb64(envelope.sig),
            mailboxID: mailboxID
        )
    }

    static func signedData(mailboxID: Data, inner: Data) -> Data {
        signLabel + mailboxID + inner
    }
}

/// An envelope that decrypted. Not yet trusted: check `isVerified(by:)`
/// against the roster's key for device `device` of member `from` before
/// using `inner`.
nonisolated struct OpenedEnvelope {
    let from: Data
    let device: Data
    let epoch: Int
    let inner: Data
    let signature: Data
    let mailboxID: Data

    /// The sender's member id, as the roster writes it.
    var fromID: String { GroupCrypto.b64(from) }

    /// The signing device's id, as the roster writes it.
    var deviceID: String { GroupCrypto.b64(device) }

    /// True if `signingPub` (X.509 DER) made the signature.
    func isVerified(by signingPub: Data) -> Bool {
        GroupCrypto.verify(
            publicDER: signingPub, data: Envelopes.signedData(mailboxID: mailboxID, inner: inner), signature: signature
        )
    }
}
