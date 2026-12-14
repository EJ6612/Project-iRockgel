//
//  InviteLink.swift
//  Project iRockgel
//

import Foundation

/// An invite, as a link (docs/sync-protocol.md, "The invite"; SRS R11.2b):
///
/// - Server-first groups: `https://<server>/join#v2.<role>.<S>`. An ordinary
///   https address, so any messaging app shows it as a link; opened in a
///   browser it shows the server's invite page (SRS R11.8f). The secret is
///   after the "#", which is never sent to a server (SRS R11.6d).
/// - The invite page's button: `rockgel://join/v2?server=<server>&r=<role>&s=<S>`.
/// - Wi-Fi-only groups: `rockgel://join/v2?r=<role>&s=<S>`, with no server.
///
/// The role lets the joiner's app ask for an account before joining as a
/// partner, coordinator or vendor (SRS R12.1a). It isn't secret, and only
/// the role in the welcome counts.
nonisolated struct InviteLink {
    /// The group's server address, without a final "/"; nil for a
    /// Wi-Fi-only group's invite.
    let server: String?
    let role: Role
    let secret: InviteSecret

    /// True if the joiner must sign in to an account first (SRS R12.1a).
    var needsAccount: Bool { server != nil && role != .viewer }

    /// The link to share, or to show as a QR code.
    var link: String {
        let s = GroupCrypto.b64(secret.bytes)
        if let server {
            return "\(server)/join#v2.\(role.rawValue).\(s)"
        }
        return "rockgel://join/v2?r=\(role.rawValue)&s=\(s)"
    }

    private static let fragmentPrefix = "v2."

    /// Reads an invite pasted, scanned or opened in any of its forms. Spaces
    /// and line breaks around it, or inside it from a message app wrapping a
    /// long line, are ignored.
    ///
    /// - Returns: nil if it isn't a Rockgel invite this app understands.
    static func parse(_ text: String) -> InviteLink? {
        let link = String(text.filter { !$0.isWhitespace })
        let lower = link.lowercased()
        if lower.hasPrefix("https://") {
            return parseHTTPS(link)
        }
        if lower.hasPrefix("rockgel://") {
            return parseApp(link)
        }
        return nil
    }

    // https://<server>/join#v2.<role>.<S>
    private static func parseHTTPS(_ link: String) -> InviteLink? {
        guard let components = URLComponents(string: link),
              let fragment = components.percentEncodedFragment,
              fragment.hasPrefix(fragmentPrefix)
        else { return nil }
        let parts = fragment.dropFirst(fragmentPrefix.count).split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let role = Role(rawValue: String(parts[0])),
              let secret = secretOrNil(String(parts[1])),
              let authority = authority(of: components)
        else { return nil }
        let path = components.percentEncodedPath
        guard path.hasSuffix("/join") else { return nil }
        let base = String(path.dropLast("/join".count))
        guard let server = normalizeServer("https://\(authority)\(base)") else { return nil }
        return InviteLink(server: server, role: role, secret: secret)
    }

    // rockgel://join/v2?server=<server>&r=<role>&s=<S>, or with no server for Wi-Fi.
    private static func parseApp(_ link: String) -> InviteLink? {
        let prefix = "rockgel://join/v2"
        guard link.lowercased().hasPrefix(prefix) else { return nil }
        let rest = String(link.dropFirst(prefix.count))
        guard rest.isEmpty || rest.hasPrefix("?") else { return nil }
        var params: [String: String] = [:]
        for pair in rest.dropFirst().split(separator: "&") where !pair.isEmpty {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let name = String(pieces[0])
            let raw = pieces.count > 1 ? String(pieces[1]) : ""
            // As java.net.URLDecoder reads it: "+" is a space.
            guard let value = raw.replacingOccurrences(of: "+", with: " ").removingPercentEncoding else { return nil }
            params[name] = value
        }
        guard let secret = params["s"].flatMap(secretOrNil),
              let role = params["r"].flatMap(Role.init(rawValue:))
        else { return nil }
        var server: String?
        if let address = params["server"] {
            guard let normalized = normalizeServer(address) else { return nil }
            server = normalized
        }
        return InviteLink(server: server, role: role, secret: secret)
    }

    private static func secretOrNil(_ text: String) -> InviteSecret? {
        guard let bytes = try? GroupCrypto.unb64(text, length: secretBytes) else { return nil }
        return try? InviteSecret(bytes)
    }

    private static func authority(of components: URLComponents) -> String? {
        guard let host = components.percentEncodedHost, !host.isEmpty else { return nil }
        if let port = components.port {
            return "\(host):\(port)"
        }
        return host
    }

    /// A server address as the apps keep it: https only (SRS R11.11b), with
    /// no final "/", query or fragment. Nil if it isn't one.
    static func normalizeServer(_ address: String) -> String? {
        var trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              components.percentEncodedQuery == nil,
              components.percentEncodedFragment == nil,
              components.percentEncodedUser == nil,
              let authority = authority(of: components)
        else { return nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        return "https://" + authority.lowercased() + path
    }
}

/// The host of a server address, to show the user, e.g. "rockgel.ej6612.dev"
/// for "https://rockgel.ej6612.dev". The address itself if it has none.
nonisolated func serverHost(_ server: String) -> String {
    URLComponents(string: server)?.host ?? server
}
