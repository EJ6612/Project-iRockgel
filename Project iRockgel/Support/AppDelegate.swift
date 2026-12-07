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
}
