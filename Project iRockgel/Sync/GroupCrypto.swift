//
//  GroupCrypto.swift
//  Project iRockgel
//

import CryptoKit
import Foundation

/// The cryptography of group sync, exactly as the sync protocol defines it
/// (docs/sync-protocol.md in the server repository, "Cryptography"; SRS
/// R11.6). The Android app makes the same bytes, so nothing here may change
/// without changing the protocol.
///
/// AES-256-GCM, HKDF-SHA256, ECDSA and ECDH on P-256, SHA-256, all from
/// CryptoKit. Keys are kept as the Android app keeps them: private keys in
/// PKCS#8 DER, public keys in X.509 SubjectPublicKeyInfo DER.
nonisolated enum GroupCrypto {
    /// The first byte of every encrypted value: the format version.
    static let format: UInt8 = 0x01

    static let nonceLength = 12
    static let tagLength = 16

    static func randomBytes(_ count: Int) -> Data {
        SecureRandom.bytes(count)
    }

    static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts {
            hasher.update(data: part)
        }
        return Data(hasher.finalize())
    }

    static func hmac(key: Data, data: Data) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: key)))
    }

    /// HKDF-SHA256 (RFC 5869). An empty salt means 32 zero bytes, as on Android.
    static func hkdf(ikm: Data, salt: Data, info: Data, length: Int = 32) -> Data {
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: salt.isEmpty ? Data(count: 32) : salt,
            info: info,
            outputByteCount: length
        )
        return key.withUnsafeBytes { Data($0) }
    }

    /// `HKDF(k, "label")` in the protocol: a salt of 32 zero bytes, the
    /// UTF-8 label as info, 32 bytes out.
    static func derive(_ key: Data, _ label: String) -> Data {
        hkdf(ikm: key, salt: Data(count: 32), info: Data(label.utf8))
    }

    // MARK: P-256 keys

    /// A new key pair: the private key in PKCS#8 DER, the public key in X.509 DER.
    struct KeyPair {
        let privateDER: Data
        let publicDER: Data
    }

    /// A new P-256 key pair. The same bytes work for signing and for key
    /// agreement, as on Android, where one EC key type does both.
    static func newKeyPair() -> KeyPair {
        let key = P256.Signing.PrivateKey()
        return KeyPair(privateDER: key.derRepresentation, publicDER: key.publicKey.derRepresentation)
    }

    /// ECDSA P-256 with SHA-256; the signature is DER-encoded.
    static func sign(privateDER: Data, data: Data) throws -> Data {
        let key: P256.Signing.PrivateKey
        do {
            key = try P256.Signing.PrivateKey(derRepresentation: privateDER)
        } catch {
            throw GroupProtocolError.invalid("Bad private key")
        }
        return try key.signature(for: data).derRepresentation
    }

    /// False for a bad signature or a key that can't be read.
    static func verify(publicDER: Data, data: Data, signature: Data) -> Bool {
        guard let key = try? P256.Signing.PublicKey(derRepresentation: publicDER),
              let parsed = try? P256.Signing.ECDSASignature(derRepresentation: signature)
        else { return false }
        return key.isValidSignature(parsed, for: data)
    }

    /// The ECDH shared secret: the x-coordinate, 32 bytes, as javax.crypto gives it.
    static func ecdh(privateDER: Data, publicDER: Data) throws -> Data {
        do {
            let mine = try P256.KeyAgreement.PrivateKey(derRepresentation: privateDER)
            let theirs = try P256.KeyAgreement.PublicKey(derRepresentation: publicDER)
            let shared = try mine.sharedSecretFromKeyAgreement(with: theirs)
            return shared.withUnsafeBytes { Data($0) }
        } catch {
            throw GroupProtocolError.invalid("Bad key")
        }
    }

    /// True if `der` is a P-256 public key.
    static func isPublicKey(_ der: Data) -> Bool {
        (try? P256.Signing.PublicKey(derRepresentation: der)) != nil
    }

    // MARK: AES-256-GCM

    /// `0x01 || nonce || AES-GCM(key, nonce, plaintext, aad)`.
    static func encrypt(key: Data, plaintext: Data, aad: Data? = nil) throws -> Data {
        let box = try gcmSeal(key: key, plaintext: plaintext, aad: aad)
        return Data([format]) + box
    }

    /// Reverses `encrypt`.
    ///
    /// - Throws: `GroupProtocolError` if it doesn't decrypt.
    static func decrypt(key: Data, sealed: Data, aad: Data? = nil) throws -> Data {
        let bytes = Data(sealed)
        guard let first = bytes.first, first == format else { throw GroupProtocolError.unknownFormat }
        guard bytes.count >= 1 + nonceLength + tagLength else { throw GroupProtocolError.invalid("Too short") }
        return try gcmOpen(key: key, box: Data(bytes.dropFirst()), aad: aad)
    }

    /// `nonce || ciphertext || tag`.
    private static func gcmSeal(key: Data, plaintext: Data, aad: Data?) throws -> Data {
        let symmetric = SymmetricKey(data: key)
        let box: AES.GCM.SealedBox
        if let aad {
            box = try AES.GCM.seal(plaintext, using: symmetric, nonce: AES.GCM.Nonce(), authenticating: aad)
        } else {
            box = try AES.GCM.seal(plaintext, using: symmetric, nonce: AES.GCM.Nonce())
        }
        guard let combined = box.combined else { throw GroupProtocolError.invalid("Can't encrypt") }
        return combined
    }

    private static func gcmOpen(key: Data, box: Data, aad: Data?) throws -> Data {
        do {
            let sealed = try AES.GCM.SealedBox(combined: box)
            let symmetric = SymmetricKey(data: key)
            if let aad {
                return try AES.GCM.open(sealed, using: symmetric, authenticating: aad)
            }
            return try AES.GCM.open(sealed, using: symmetric)
        } catch {
            throw GroupProtocolError.invalid("Doesn't decrypt")
        }
    }

    /// AES-256-GCM with a given 12-byte `nonce`: `ciphertext || tag`. For
    /// Wi-Fi frames, whose nonces are counters ("Connection").
    static func gcmSeal(key: Data, nonce: Data, plaintext: Data, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(
            plaintext, using: SymmetricKey(data: key), nonce: try AES.GCM.Nonce(data: nonce), authenticating: aad
        )
        return box.ciphertext + box.tag
    }

    /// Reverses `gcmSeal(key:nonce:plaintext:aad:)`.
    ///
    /// - Throws: `GroupProtocolError` if it doesn't decrypt.
    static func gcmOpen(key: Data, nonce: Data, sealed: Data, aad: Data) throws -> Data {
        do {
            guard sealed.count >= tagLength else { throw GroupProtocolError.invalid("Too short") }
            let box = try AES.GCM.SealedBox(
                nonce: try AES.GCM.Nonce(data: nonce), ciphertext: sealed.dropLast(tagLength), tag: sealed.suffix(tagLength)
            )
            return try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: aad)
        } catch {
            throw GroupProtocolError.invalid("Doesn't decrypt")
        }
    }

    // MARK: Sealing to one phone

    /// Encrypts `plaintext` so only the holder of `recipientPublicDER`'s
    /// private key can read it ("Sealing to one phone"):
    /// `0x01 || len(e) (2 bytes) || e || nonce || AES-GCM(key, nonce, plaintext)`,
    /// where `e` is a new ephemeral public key and
    /// key = HKDF(ECDH, salt = e || recipient, "rockgel/seal/v1").
    static func seal(recipientPublicDER: Data, plaintext: Data) throws -> Data {
        let ephemeral = newKeyPair()
        let shared = try ecdh(privateDER: ephemeral.privateDER, publicDER: recipientPublicDER)
        let key = sealKey(shared: shared, ephemeralDER: ephemeral.publicDER, recipientDER: recipientPublicDER)
        let length = ephemeral.publicDER.count
        var out = Data([format, UInt8(length >> 8), UInt8(length & 0xFF)])
        out.append(ephemeral.publicDER)
        out.append(try gcmSeal(key: key, plaintext: plaintext, aad: nil))
        return out
    }

    /// Opens what `seal` made for this phone.
    ///
    /// - Throws: `GroupProtocolError` if it isn't for this phone.
    static func open(privateDER: Data, publicDER: Data, sealed: Data) throws -> Data {
        let bytes = Data(sealed)
        guard let first = bytes.first, first == format else { throw GroupProtocolError.unknownFormat }
        guard bytes.count >= 3 else { throw GroupProtocolError.invalid("Too short") }
        let high = Int(bytes[1])
        let length = (high << 8) | Int(bytes[2])
        guard length > 0, length <= 256, bytes.count >= 3 + length + nonceLength + tagLength else {
            throw GroupProtocolError.invalid("Bad sealed value")
        }
        let ephemeralDER = Data(bytes[3..<(3 + length)])
        let shared = try ecdh(privateDER: privateDER, publicDER: ephemeralDER)
        let key = sealKey(shared: shared, ephemeralDER: ephemeralDER, recipientDER: publicDER)
        return try gcmOpen(key: key, box: Data(bytes[(3 + length)...]), aad: nil)
    }

    private static func sealKey(shared: Data, ephemeralDER: Data, recipientDER: Data) -> Data {
        hkdf(ikm: shared, salt: ephemeralDER + recipientDER, info: Data("rockgel/seal/v1".utf8))
    }

    // MARK: Encodings

    /// Unpadded base64url, the protocol's text form of binary values.
    static func b64(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Reverses `b64`.
    ///
    /// - Throws: `GroupProtocolError` if it isn't base64url.
    static func unb64(_ text: String) throws -> Data {
        guard !text.contains("+"), !text.contains("/") else { throw GroupProtocolError.invalid("Not base64url") }
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 = base64.replacingOccurrences(of: "=", with: "")
        guard base64.count % 4 != 1 else { throw GroupProtocolError.invalid("Not base64url") }
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { throw GroupProtocolError.invalid("Not base64url") }
        return data
    }

    /// `unb64` that also checks the length.
    static func unb64(_ text: String, length: Int) throws -> Data {
        let data = try unb64(text)
        guard data.count == length else { throw GroupProtocolError.invalid("Wrong length") }
        return data
    }

    /// A big-endian 8-byte integer.
    static func long8(_ value: UInt64) -> Data {
        withUnsafeBytes(of: value.bigEndian) { Data($0) }
    }
}

/// Data from another phone, or the server, that doesn't follow the
/// protocol, or doesn't decrypt or verify.
nonisolated enum GroupProtocolError: Error, Equatable {
    case invalid(String)
    /// A format version this app doesn't know: the other phone has a newer
    /// app ("Versioning").
    case unknownFormat
}

/// The length of every shared secret.
nonisolated let secretBytes = 32
/// Member ids, device ids and reader ids.
nonisolated let idBytes = 16

// MARK: - Derived keys

// The values each phone derives from its secrets (docs/sync-protocol.md,
// "Keys"). A shared secret only sets a mailbox's address and encrypts what is
// in it; access to the server is always a device key or an account's grant.

/// The group secret `G` for one epoch. Held by partners, the Day-of
/// Coordinator and viewers, never vendors (SRS R11.6b).
nonisolated struct GroupSecret {
    let bytes: Data
    let mailboxID: Data
    let encryptKey: Data

    init(_ bytes: Data) throws {
        guard bytes.count == secretBytes else { throw GroupProtocolError.invalid("Wrong length") }
        self.bytes = bytes
        mailboxID = GroupCrypto.derive(bytes, "rockgel/group/mailbox")
        encryptKey = GroupCrypto.derive(bytes, "rockgel/group/encrypt")
    }

    /// Encrypts the team cloud ("The team cloud", SRS R11.7).
    var cloudKey: Data { GroupCrypto.derive(bytes, "rockgel/group/cloud") }

    /// `groupWifi`: the key of the group's Wi-Fi tag and connections (SRS R13).
    var wifiKey: Data { GroupCrypto.derive(bytes, "rockgel/wifi/group") }

    static func generate() -> GroupSecret {
        // A fresh secret always has the right length.
        try! GroupSecret(GroupCrypto.randomBytes(secretBytes))
    }
}

/// This device's own secret `P`, which never leaves it. Every device has
/// its own server access key (SRS R11.8b).
nonisolated struct DeviceSecret {
    let bytes: Data

    init(_ bytes: Data) throws {
        guard bytes.count == secretBytes else { throw GroupProtocolError.invalid("Wrong length") }
        self.bytes = bytes
    }

    static func generate() -> DeviceSecret {
        try! DeviceSecret(GroupCrypto.randomBytes(secretBytes))
    }

    /// The device key: this device's access to the server.
    var deviceKey: Data { GroupCrypto.derive(bytes, "rockgel/device/access") }

    /// SHA-256 of the device key, the form the server and other members know it by.
    var deviceKeyHash: Data { GroupCrypto.sha256(deviceKey) }

    /// A viewer's inbox secret `I`; an account's is in its keyring.
    var viewerInboxSecret: InboxSecret { try! InboxSecret(GroupCrypto.derive(bytes, "rockgel/inbox/secret")) }
}

/// A member's inbox secret `I`: their personal inbox, where a new group
/// secret or a snapshot arrives.
nonisolated struct InboxSecret {
    let bytes: Data

    init(_ bytes: Data) throws {
        guard bytes.count == secretBytes else { throw GroupProtocolError.invalid("Wrong length") }
        self.bytes = bytes
    }

    var inboxID: Data { GroupCrypto.derive(bytes, "rockgel/inbox/mailbox") }

    /// Lets the group send to the inbox during `epoch`; replaced at every new epoch.
    func sendKey(epoch: Int) -> Data {
        GroupCrypto.derive(bytes, "rockgel/inbox/send/\(epoch)")
    }
}

/// An invite's one-time secret `S` (docs/sync-protocol.md, "Joining"; SRS R11.6d).
nonisolated struct InviteSecret {
    let bytes: Data

    init(_ bytes: Data) throws {
        guard bytes.count == secretBytes else { throw GroupProtocolError.invalid("Wrong length") }
        self.bytes = bytes
    }

    static func generate() -> InviteSecret {
        try! InviteSecret(GroupCrypto.randomBytes(secretBytes))
    }

    /// `T`: the server knows the invite only by SHA-256 of this.
    var token: Data { GroupCrypto.derive(bytes, "rockgel/invite/token") }
    /// `Kinv`: encrypts the join request.
    var key: Data { GroupCrypto.derive(bytes, "rockgel/invite/key") }
    /// Names the invite in `invite` messages; unlike `token`, it gives no way to join.
    var id: Data { GroupCrypto.derive(bytes, "rockgel/invite/id") }

    /// The 6-digit code both phones show for `request`, the exact join
    /// request bytes: the first 4 bytes of an HMAC as an unsigned
    /// big-endian number, mod 1,000,000, with leading zeros (SRS R11.2d).
    func code(request: Data) -> String {
        let mac = Array(GroupCrypto.hmac(key: GroupCrypto.derive(bytes, "rockgel/invite/code"), data: request))
        var number: UInt32 = 0
        for byte in mac.prefix(4) {
            number = (number << 8) | UInt32(byte)
        }
        let text = String(number % 1_000_000)
        return String(repeating: "0", count: 6 - text.count) + text
    }
}
