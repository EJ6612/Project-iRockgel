//
//  TeamCloud.swift
//  Project iRockgel
//

import Foundation

/// The team cloud's format (docs/sync-protocol.md, "The team cloud", SRS R11.7):
///
/// ```
/// inner  = the snapshot payload
/// signed = JSON { from, device, epoch, payload: b64(inner),
///                 sig: b64(ECDSA(device signing key, "rockgel/cloud/v1" || epoch || inner)) }
/// body   = 0x01 || epoch || nonce || AES-GCM(HKDF(G, "rockgel/group/cloud"), nonce, signed,
///                                            aad = "rockgel/cloud/v1" || epoch)
/// ```
///
/// `epoch` is 4 bytes, big-endian, and is outside the encryption so a device
/// can tell which group secret opens a copy.
nonisolated enum TeamCloud {
    private static let label = Data("rockgel/cloud/v1".utf8)
    private static let headerBytes = 5

    private struct Signed: Codable {
        var from: String
        var device: String
        var epoch: Int
        var payload: String
        var sig: String
    }

    /// Encrypts and signs `snapshot` for `epoch` with `secret`, that epoch's group secret.
    static func seal(_ snapshot: SnapshotPayload, signer: Envelopes.Signer, epoch: Int, secret: GroupSecret) throws -> Data {
        let inner = try GroupPayload.snapshot(snapshot).encoded()
        let epochData = epochBytes(epoch)
        let sig = try GroupCrypto.sign(privateDER: signer.signingPrivateDER, data: label + epochData + inner)
        let signed = try GroupJSON.encode(Signed(
            from: GroupCrypto.b64(signer.memberID), device: GroupCrypto.b64(signer.deviceID), epoch: epoch,
            payload: GroupCrypto.b64(inner), sig: GroupCrypto.b64(sig)
        ))
        // GroupCrypto.encrypt gives 0x01 || nonce || ciphertext: the epoch goes after the format byte.
        let sealed = try GroupCrypto.encrypt(key: secret.cloudKey, plaintext: signed, aad: label + epochData)
        return Data([sealed[sealed.startIndex]]) + epochData + sealed.dropFirst()
    }

    /// The epoch a copy is encrypted for, read without opening it.
    ///
    /// - Throws: `GroupProtocolError` if it isn't a team cloud this app can read.
    static func epochOf(_ body: Data) throws -> Int {
        let bytes = [UInt8](body.prefix(headerBytes))
        guard let first = bytes.first, first == GroupCrypto.format else { throw GroupProtocolError.unknownFormat }
        guard bytes.count == headerBytes else { throw GroupProtocolError.invalid("Too short") }
        let epoch = bytes[1...4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        guard epoch >= 1, epoch <= UInt32(Int32.max) else { throw GroupProtocolError.invalid("Bad epoch") }
        return Int(epoch)
    }

    /// Decrypts a copy with `secret`, the group secret of its epoch. The
    /// signature isn't checked here: see `Opened.signedByEditor(in:)`.
    ///
    /// - Throws: `GroupProtocolError` if it doesn't decrypt or isn't a snapshot.
    static func open(_ body: Data, secret: GroupSecret) throws -> Opened {
        let epoch = try epochOf(body)
        let epochData = epochBytes(epoch)
        let bytes = Data(body)
        let sealed = Data([bytes[0]]) + bytes.dropFirst(headerBytes)
        let signed = try GroupJSON.decode(
            Signed.self, from: GroupCrypto.decrypt(key: secret.cloudKey, sealed: sealed, aad: label + epochData)
        )
        guard signed.epoch == epoch else { throw GroupProtocolError.invalid("Epoch doesn't match") }
        let inner = try GroupCrypto.unb64(signed.payload)
        guard case .snapshot(let snapshot)? = try GroupPayload.decode(inner) else {
            throw GroupProtocolError.invalid("Not a snapshot")
        }
        guard snapshot.epoch == epoch else { throw GroupProtocolError.invalid("Epoch doesn't match") }
        return Opened(
            fromID: GroupCrypto.b64(try GroupCrypto.unb64(signed.from, length: idBytes)),
            deviceID: GroupCrypto.b64(try GroupCrypto.unb64(signed.device, length: idBytes)),
            epoch: epoch,
            snapshot: snapshot,
            signedData: label + epochData + inner,
            signature: try GroupCrypto.unb64(signed.sig)
        )
    }

    private static func epochBytes(_ epoch: Int) -> Data {
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: epoch).bigEndian) { Data($0) }
    }

    /// An opened copy.
    struct Opened {
        let fromID: String
        let deviceID: String
        let epoch: Int
        let snapshot: SnapshotPayload
        fileprivate let signedData: Data
        fileprivate let signature: Data

        /// True if a partner's or the coordinator's device in `roster`, the
        /// roster of the copy's epoch, signed it (SRS R11.6e).
        func signedByEditor(in roster: [Member]) -> Bool {
            guard let sender = roster.first(where: { $0.id == fromID }), sender.role.canEdit,
                  let key = sender.deviceSigningKey(deviceID)
            else { return false }
            return GroupCrypto.verify(publicDER: key, data: signedData, signature: signature)
        }
    }
}
