//
//  ContactLinks.swift
//  Project iRockgel
//

import Foundation

/// Links that hand off to other apps to contact or find a vendor
/// (SRS R6.2c to R6.2e): Phone, Messages, Mail and Maps.
///
/// None of these send anything by themselves. The Phone app asks before
/// calling, and the user sends messages and emails from those apps.
enum ContactLinks {
    /// The number with only digits and a leading "+", e.g. "+15550100" for
    /// "+1 (555) 0100".
    static func dialableNumber(_ phone: String) -> String {
        let trimmedPhone = phone.trimmed
        let digits = trimmedPhone.filter { $0.isASCII && $0.isNumber }
        return trimmedPhone.hasPrefix("+") ? "+" + digits : digits
    }

    /// Calls the number, or nil if it has no digits.
    static func callURL(phone: String) -> URL? {
        phoneURL(scheme: "tel", phone: phone)
    }

    /// Starts a text message to the number, or nil if it has no digits.
    static func textURL(phone: String) -> URL? {
        phoneURL(scheme: "sms", phone: phone)
    }

    /// Starts an email to the address, or nil if there is none.
    static func emailURL(email: String) -> URL? {
        let address = email.trimmed
        guard !address.isEmpty else { return nil }

        // The address is the link's path, which keeps "@" as it is and
        // encodes "?" and "#", which would start the link's other parts.
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = address
        return components.url
    }

    private static func phoneURL(scheme: String, phone: String) -> URL? {
        let number = dialableNumber(phone)
        guard number.contains(where: \.isNumber) else { return nil }
        return URL(string: "\(scheme):\(number)")
    }

    /// Searches for the address in Maps, or nil if there is none.
    static func mapsURL(address: String) -> URL? {
        let query = address.trimmed
        guard !query.isEmpty else { return nil }

        var components = URLComponents(string: "https://maps.apple.com/")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }
}
