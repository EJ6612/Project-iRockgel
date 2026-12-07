//
//  NotificationAccess.swift
//  Project iRockgel
//

import UserNotifications

/// Asking for, and checking, permission to show reminders (SRS 1.3.1).
enum NotificationAccess {
    /// True if the system hasn't asked the user yet.
    static func isUndecided() async -> Bool {
        await status() == .notDetermined
    }

    /// True if the user turned notifications off for the app.
    static func isDenied() async -> Bool {
        await status() == .denied
    }

    /// Shows the system's "Allow notifications?" alert, if it hasn't been
    /// shown before. Whatever the user answers, they can change it later in
    /// the Settings app.
    static func requestIfUndecided() async {
        guard await isUndecided() else { return }
        _ = try? await UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound, .badge])
    }

    private static func status() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
