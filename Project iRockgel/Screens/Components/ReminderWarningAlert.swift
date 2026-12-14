//
//  ReminderWarningAlert.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// Why a reminder that was just saved won't show (SRS R9.7).
enum ReminderWarning: Equatable {
    case timePassed
    case notificationsOff

    /// The warning for a reminder at `date`, or nil if it will show.
    static func check(reminderAt date: Date?) async -> ReminderWarning? {
        guard let date else { return nil }
        if date <= .now {
            return .timePassed
        }
        if await NotificationAccess.isDenied() {
            return .notificationsOff
        }
        return nil
    }

    var title: String {
        switch self {
        case .timePassed: "Reminder Time Has Passed"
        case .notificationsOff: "Notifications Are Off"
        }
    }

    var message: String {
        switch self {
        case .timePassed:
            "Saved, but this reminder's time has already passed, so it won't go off."
        case .notificationsOff:
            "Saved, but Rockgel isn't allowed to send notifications, so this reminder won't show. "
                + "You can turn them on in Settings."
        }
    }
}

extension View {
    /// Shows `warning` after saving, then calls `onDone` (which closes the
    /// editor). For notifications that are off, it offers to open Settings.
    func reminderWarningAlert(_ warning: Binding<ReminderWarning?>, onDone: @escaping () -> Void) -> some View {
        modifier(ReminderWarningAlert(warning: warning, onDone: onDone))
    }
}

private struct ReminderWarningAlert: ViewModifier {
    @Environment(\.openURL) private var openURL
    @Binding var warning: ReminderWarning?
    let onDone: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            warning?.title ?? "",
            isPresented: Binding(
                get: { warning != nil },
                set: { isShown in
                    if !isShown {
                        warning = nil
                    }
                }
            ),
            presenting: warning
        ) { warning in
            if warning == .notificationsOff {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                        openURL(url)
                    }
                    onDone()
                }
            }
            Button("OK", role: .cancel, action: onDone)
        } message: { warning in
            Text(warning.message)
        }
    }
}
