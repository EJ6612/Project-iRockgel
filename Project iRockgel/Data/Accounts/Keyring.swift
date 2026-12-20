//
//  Keyring.swift
//  Project iRockgel
//

import Foundation

/// A JSON value, kept exactly as read, so parts of the keyring this app
/// doesn't use yet (its teams, SRS R11) go back to the server unchanged.
nonisolated enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value):
            // Whole numbers, such as versions and epochs, stay whole.
            if value == value.rounded(), abs(value) < 9e15 {
                try container.encode(Int64(value))
            } else {
                try container.encode(value)
            }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }
}

/// An account's keyring (docs/sync-protocol.md, "The keyring"; SRS R12.3b):
/// everything a newly signed-in device needs except the plan. Stored on the
/// server encrypted with the account key `A`, which the server never has.
///
/// Binary values are base64url. Every field is kept as read, including any
/// this app doesn't know, so writing it back never loses another device's
/// data.
nonisolated struct Keyring: Equatable, Sendable {
    /// The whole keyring.
    private(set) var fields: [String: JSONValue]

    struct Identity: Equatable {
        /// PKCS#8 DER.
        var signingPrivate: Data
        var agreementPrivate: Data
        /// X.509 DER.
        var signingPublic: Data
        var agreementPublic: Data
    }

    /// The member's identity keys.
    var identity: Identity? {
        guard let object = fields["identity"]?.objectValue,
              let signingPrivate = object["signingPrivate"]?.stringValue.flatMap({ try? GroupCrypto.unb64($0) }),
              let agreementPrivate = object["agreementPrivate"]?.stringValue.flatMap({ try? GroupCrypto.unb64($0) }),
              let signingPublic = object["signingPub"]?.stringValue.flatMap({ try? GroupCrypto.unb64($0) }),
              let agreementPublic = object["agreementPub"]?.stringValue.flatMap({ try? GroupCrypto.unb64($0) })
        else { return nil }
        return Identity(signingPrivate: signingPrivate, agreementPrivate: agreementPrivate,
                        signingPublic: signingPublic, agreementPublic: agreementPublic)
    }

    /// `I`, which sets the account's personal inbox.
    var inboxSecret: Data? {
        fields["inboxSecret"]?.stringValue.flatMap { try? GroupCrypto.unb64($0, length: 32) }
    }

    /// The teams the account is in, as stored (SRS R11).
    var teams: [JSONValue] {
        fields["teams"]?.arrayValue ?? []
    }

    init(fields: [String: JSONValue]) {
        self.fields = fields
    }

    /// - Throws: if it isn't a keyring.
    init(jsonData: Data) throws {
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: jsonData)
        guard fields["identity"]?.objectValue != nil, fields["inboxSecret"]?.stringValue != nil else {
            throw GroupCrypto.ProtocolError.malformed
        }
        self.fields = fields
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(fields)
    }

    /// A new account's keyring: new identity keys and inbox secret, and no
    /// teams yet.
    static func generate() -> Keyring {
        let signing = GroupCrypto.newSigningKey()
        let agreement = GroupCrypto.newAgreementKey()
        return Keyring(fields: [
            "version": .number(1),
            "identity": .object([
                "signingPrivate": .string(GroupCrypto.b64(signing.privateKey)),
                "agreementPrivate": .string(GroupCrypto.b64(agreement.privateKey)),
                "signingPub": .string(GroupCrypto.b64(signing.publicKey)),
                "agreementPub": .string(GroupCrypto.b64(agreement.publicKey))
            ]),
            "inboxSecret": .string(GroupCrypto.b64(GroupCrypto.randomBytes(32))),
            "teams": .array([])
        ])
    }
}

nonisolated extension Keyring: Codable {
    init(from decoder: Decoder) throws {
        try self.init(fields: decoder.singleValueContainer().decode([String: JSONValue].self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(fields)
    }
}
