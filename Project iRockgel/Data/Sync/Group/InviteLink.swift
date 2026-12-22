//
//  InviteLink.swift
//  Project iRockgel
//

import Foundation

/// An invite as a link (docs/sync-protocol.md, "The invite"; SRS R11.2b):
///
/// - Server-first teams: `https://<server>/join#v2.<role>.<S>`. An ordinary
///   link any messaging app shows; the secret is after the "#", which is
///   never sent to a server (SRS R11.6d). The QR code holds the same link.
/// - The invite page's button: `rockgel://join/v2?server=<server>&r=<role>&s=<S>`.
/// - Wi-Fi-only teams: `rockgel://join/v2?r=<role>&s=<S>`, with no server.
///
/// The role lets the joiner's app ask for an account first (SRS R12.1a); it
/// isn't secret, and only the role in the welcome counts.
nonisolated struct InviteLink: Equatable, Sendable {
    /// The team's server, without a final "/"; nil for a Wi-Fi-only team.
    let server: String?
    let role: TeamRole
    let secret: InviteSecret

    /// True if the joiner must sign in to an account first (SRS R12.1a).
    var needsAccount: Bool { server != nil && role != .viewer }

    /// The link to share, or to show as a QR code.
    var link: String {
        let s = GroupCrypto.b64(secret.bytes)
        if let server { return "\(server)/join#v2.\(role.rawValue).\(s)" }
        return "rockgel://join/v2?r=\(role.rawValue)&s=\(s)"
    }

    /// The form the server's invite page opens the app with.
    var appLink: String {
        let s = GroupCrypto.b64(secret.bytes)
        guard let server else { return link }
        let encoded = server.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? server
        return "rockgel://join/v2?server=\(encoded)&r=\(role.rawValue)&s=\(s)"
    }

    /// Reads an invite pasted, scanned or opened in any of its forms. Spaces
    /// and line breaks, from a message app wrapping a long line, are ignored.
    ///
    /// - Returns: nil if it isn't a Rockgel invite this app understands.
    static func parse(_ text: String) -> InviteLink? {
        let link = String(text.filter { !$0.isWhitespace })
        guard let components = URLComponents(string: link) else { return nil }
        switch components.scheme?.lowercased() {
        case "https": return parseHTTPS(components)
        case "rockgel": return parseApp(link)
        default: return nil
        }
    }

    // https://<server>/join#v2.<role>.<S>
    private static func parseHTTPS(_ components: URLComponents) -> InviteLink? {
        guard let fragment = components.percentEncodedFragment, fragment.hasPrefix("v2.") else { return nil }
        let parts = fragment.dropFirst(3).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, let role = TeamRole(rawValue: String(parts[0])),
              let secret = secret(String(parts[1])),
              let host = components.percentEncodedHost, !host.isEmpty
        else { return nil }
        let path = components.percentEncodedPath
        guard path.hasSuffix("/join") else { return nil }
        let base = String(path.dropLast("/join".count))
        let port = components.port.map { ":\($0)" } ?? ""
        guard let server = RockgelServer.normalize("https://\(host)\(port)\(base)") else { return nil }
        return InviteLink(server: server, role: role, secret: secret)
    }

    // rockgel://join/v2?server=<server>&r=<role>&s=<S>, or with no server for Wi-Fi.
    private static func parseApp(_ link: String) -> InviteLink? {
        let prefix = "rockgel://join/v2"
        guard link.lowercased().hasPrefix(prefix) else { return nil }
        let rest = link.dropFirst(prefix.count)
        guard rest.isEmpty || rest.hasPrefix("?") else { return nil }
        var params: [String: String] = [:]
        for pair in rest.dropFirst().split(separator: "&") {
            let name = String(pair.prefix { $0 != "=" })
            let value = pair.contains("=") ? String(pair.drop { $0 != "=" }.dropFirst()) : ""
            params[name] = value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
        }
        guard let secret = params["s"].flatMap(secret), let role = params["r"].flatMap(TeamRole.init(rawValue:))
        else { return nil }
        var server: String?
        if let address = params["server"] {
            guard let normalized = RockgelServer.normalize(address) else { return nil }
            server = normalized
        }
        return InviteLink(server: server, role: role, secret: secret)
    }

    private static func secret(_ text: String) -> InviteSecret? {
        (try? GroupCrypto.unb64(text, length: GroupKeys.secretBytes)).map(InviteSecret.init(bytes:))
    }
}
