//
//  Project_iRockgelApp.swift
//  Project iRockgel
//
//  Created by Elijah Dodge on 12/7/26.
//

import SwiftUI
import SwiftData

@main
struct Project_iRockgelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // The theme chosen on the Profile tab (SRS R2.5d). Changing it there
    // re-themes the whole app straight away.
    @AppStorage(StorageKeys.themeMode) private var themeMode: ThemeMode = .system

    var body: some Scene {
        WindowGroup {
            RootView()
                .appTheme(themeMode)
        }
        .modelContainer(AppModelContainer.shared)
        // Automatic backups while the app is closed (SRS R10.6).
        .backgroundTask(.appRefresh(BackgroundWork.refreshIdentifier)) {
            await BackgroundWork.runRefresh()
        }
    }
}
