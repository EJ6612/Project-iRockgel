//
//  RockgelServer.swift
//  Project iRockgel
//

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Which Rockgel server sharing uses (SRS R11.11): the Rockgel server, or
/// the user's own running the open-source code (R11.10b). The app only
/// contacts the one chosen, and only when the user asks (R11.11f, R14).
enum RockgelServer {
    /// The Rockgel server, the default (SRS R11.11a). The same as Android's.
    static let defaultAddress = "https://rockgel.ej6612.dev"

    /// The server API version this app speaks (docs/cloud-api.md).
    static let apiVersion = 2

    /// `service` in `GET /v2/info` from a Rockgel server.
    static let serviceName = "rockgel-server"

    /// The server chosen on the Sharing screen.
    static func current(_ defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: TeamKeys.server).flatMap(normalize) ?? defaultAddress
    }

    /// Saves `address` as the chosen server; the Rockgel server is saved as
    /// nothing, so a change to its address in an update follows.
    static func save(_ address: String, _ defaults: UserDefaults = .standard) {
        if address == defaultAddress {
            defaults.removeObject(forKey: TeamKeys.server)
        } else {
            defaults.set(address, forKey: TeamKeys.server)
        }
    }

    /// A server address in the form the apps compare and store, e.g.
    /// "https://rockgel.example.com" (lower-case host, no final "/"), or nil
    /// if it isn't an HTTPS address. Matches Android's `normalizeServer`.
    nonisolated static func normalize(_ address: String) -> String? {
        var trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "https",
              let host = components.percentEncodedHost, !host.isEmpty,
              components.percentEncodedQuery == nil, components.percentEncodedFragment == nil,
              components.user == nil, components.password == nil
        else { return nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") { path.removeLast() }
        let port = components.port.map { ":\($0)" } ?? ""
        return "https://\(host.lowercased())\(port)\(path)"
    }

    /// What a user typed, with "https://" added if they left it out, as an
    /// address; nil if it can't be one.
    static func address(fromTyped typed: String) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalize(trimmed.contains("://") ? trimmed : "https://\(trimmed)")
    }

    /// The host to show the user, e.g. "rockgel.ej6612.dev".
    static func host(of address: String) -> String {
        URLComponents(string: address)?.host ?? address
    }

    /// `GET /v2/info`: what a server says about itself (docs/cloud-api.md).
    struct Info: Decodable, Equatable {
        var service: String
        var apiVersion: Int
        var serverVersion: String?
        var privacyPolicy: String?
        var termsOfUse: String?
        var source: String?
        /// The web portal's address (SRS R12.8), e.g. "https://rockgel.example.com/account".
        var portal: String?
    }

    /// Where the web portal of `server` is (SRS R12.8): the one its info
    /// gives if it is on the same server, or else `<server>/account`, so a
    /// link from a server can't send the user to another site.
    static func portal(of server: String, info: Info?) -> String {
        if let portal = info?.portal, portal == server || portal.hasPrefix(server + "/") {
            return portal
        }
        return server + "/account"
    }

    /// The privacy policy and terms of use of `server` (SRS R14.5): the
    /// ones its info gives, or else `<server>/privacy` and `<server>/terms`.
    static func policies(of server: String, info: Info?) -> (privacy: String, terms: String) {
        func https(_ link: String?) -> String? {
            guard let link, link.lowercased().hasPrefix("https://") else { return nil }
            return link
        }
        return (https(info?.privacyPolicy) ?? server + "/privacy", https(info?.termsOfUse) ?? server + "/terms")
    }

    /// Why an address can't be used, as the app says it (SRS R11.11b).
    enum CheckProblem: Error, Equatable {
        case notHTTPS
        case unreachable
        case notRockgel
        case incompatible

        var message: String {
            switch self {
            case .notHTTPS:
                "Enter the server's address, such as https://rockgel.example.com. \(AppInfo.name) only uses servers over HTTPS."
            case .unreachable:
                "Couldn't reach that server securely. Check the address and your internet connection."
            case .notRockgel:
                "That address isn't a Rockgel server."
            case .incompatible:
                "That server needs a different version of \(AppInfo.name). Check for an update."
            }
        }
    }

    /// Checks what a server answered to `GET /v2/info`.
    static func checkInfo(_ data: Data) throws -> Info {
        guard let info = try? JSONDecoder().decode(Info.self, from: data),
              info.service == serviceName
        else { throw CheckProblem.notRockgel }
        guard info.apiVersion == apiVersion else { throw CheckProblem.incompatible }
        return info
    }

    /// Checks that `typed` is the address of a Rockgel server over HTTPS
    /// with an API this app speaks (SRS R11.11b), and gives its normalized
    /// address. Contacts only that server.
    static func check(typed: String, session: URLSession = .shared) async throws -> (address: String, info: Info) {
        guard let address = address(fromTyped: typed),
              let url = URL(string: address + "/v2/info")
        else { throw CheckProblem.notHTTPS }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw CheckProblem.unreachable
        }
        // A redirect to plain HTTP, or to another address, isn't accepted.
        guard let http = response as? HTTPURLResponse,
              http.url?.scheme?.lowercased() == "https",
              http.statusCode == 200
        else { throw CheckProblem.notRockgel }
        return (address, try checkInfo(data))
    }
}
