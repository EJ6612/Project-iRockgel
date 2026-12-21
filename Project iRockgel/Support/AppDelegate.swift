//
//  AppDelegate.swift
//  Project iRockgel
//

import UIKit
import UserNotifications

/// Handles reminder notifications for the app.
///
/// TODO: open the checklist's page when its reminder is tapped, as on
/// Android.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SyncEndReminders.registerCategory()
        return true
    }

    /// Shows reminders even while the app is open. Without this, iOS hides
    /// them when the app is on screen.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Opens the event or checklist whose reminder was tapped (SRS R9.4),
    /// also when the tap launched the app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if response.actionIdentifier == SyncEndReminders.extendAction {
            await MainActor.run { TeamManager.shared.extendSync() }
            return
        }
        let userInfo = response.notification.request.content.userInfo
        let eventID = userInfo[ReminderRouter.eventIDKey] as? String
        let checklistID = userInfo[ReminderRouter.checklistIDKey] as? String
        await MainActor.run {
            ReminderRouter.shared.open(eventID: eventID, checklistID: checklistID)
        }
    }
}
