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

    @Environment(\.scenePhase) private var scenePhase

    init() {
        // Before anything stamps a change: a reinstalled phone keeps the id
        // its account and team know it by.
        DeviceIdentity.settle()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .appTheme(themeMode)
                // View-only on a viewer's or vendor's phone (SRS R11.1d).
                .teamEditing()
                // SRS R12.5: a sign-in waiting for this account's approval.
                .accountApprovals()
        }
        .modelContainer(AppModelContainer.shared)
        // SRS R10.6: an automatic backup is made when the app opens or comes
        // back to the front and one is due.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                AutoBackup.runIfDue(container: AppModelContainer.shared)
                AccountManager.shared.checkApprovals()
                // SRS R11.4b: the team syncs when the app comes on screen.
                TeamManager.shared.onAppVisible()
            }
        }
    }
}
