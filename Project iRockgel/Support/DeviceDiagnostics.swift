//
//  DeviceDiagnostics.swift
//  Project iRockgel
//

import Foundation
import UIKit

/// One line of technical information for the diagnostics email,
/// e.g. label "iOS version", value "26.2".
struct DiagnosticItem: Identifiable {
    /// A stable ID used to remember whether the user included it.
    let key: String
    let label: String
    let value: String

    var id: String { key }
}

/// Gathers basic app and phone information for troubleshooting (SRS 8.2.2.1).
///
/// PRIVACY: this only reads general technical details. It never includes the
/// couple's names, wedding date, vendors, events or checklists. Nothing is
/// sent from here: the user reviews the email and sends it from their own
/// email app (SRS 8.2.1).
enum DeviceDiagnostics {
    /// Where diagnostics emails go. The same address as the Android app.
    static let emailAddress = "ej6612.dev@outlook.com"

    static func collect() -> [DiagnosticItem] {
        var items = [
            DiagnosticItem(
                key: "app_version",
                label: "App version",
                value: "\(AppInfo.name) \(AppInfo.version) (\(AppInfo.build))"
            ),
            DiagnosticItem(
                key: "ios_version",
                label: "iOS version",
                value: UIDevice.current.systemVersion
            ),
            DiagnosticItem(
                key: "device",
                label: "Device",
                value: modelIdentifier
            )
        ]

        if let screen = currentScreen {
            let size = screen.nativeBounds.size
            items.append(
                DiagnosticItem(
                    key: "screen",
                    label: "Screen",
                    value: "\(Int(size.width)) × \(Int(size.height)) px, @\(Int(screen.scale))x"
                )
            )
        }

        items.append(
            DiagnosticItem(
                key: "language",
                label: "Language",
                value: Locale.current.localizedString(forIdentifier: Locale.current.identifier)
                    ?? Locale.current.identifier
            )
        )
        return items
    }

    /// The email body: the user's description, then the details they chose
    /// to include.
    static func emailBody(problemDescription: String, includedItems: [DiagnosticItem]) -> String {
        let description = problemDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        var lines = [
            "Describe the problem:",
            description.isEmpty ? "(not provided)" : description
        ]

        if !includedItems.isEmpty {
            lines += ["", "---", "Technical information"]
            lines += includedItems.map { "\($0.label): \($0.value)" }
        }
        return lines.joined(separator: "\n")
    }

    /// A mailto: link that opens the user's email app with everything filled in.
    static func emailURL(subject: String, body: String) -> URL? {
        // Characters that would end a query value early are encoded too.
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&=+?#")

        func encode(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
        }

        return URL(string: "mailto:\(emailAddress)?subject=\(encode(subject))&body=\(encode(body))")
    }

    /// The device's model identifier, e.g. "iPhone17,1". In the Simulator,
    /// the identifier of the device being simulated.
    private static var modelIdentifier: String {
        if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
            return "\(simulated) (Simulator)"
        }

        var systemInfo = utsname()
        uname(&systemInfo)
        let machine = withUnsafeBytes(of: &systemInfo.machine) { bytes in
            String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return machine.isEmpty ? UIDevice.current.model : machine
    }

    private static var currentScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?
            .screen
    }
}
