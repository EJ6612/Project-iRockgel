//
//  Project_iRockgelApp.swift
//  Project iRockgel
//
//  Created by Elijah Dodge on 12/7/26.
//

import SwiftUI

@main
struct Project_iRockgelApp: App {
    // The theme chosen on the Profile tab (SRS 6.2.1). Changing it there
    // re-themes the whole app straight away.
    @AppStorage(StorageKeys.themeMode) private var themeMode: ThemeMode = .system

    var body: some Scene {
        WindowGroup {
            ContentView()
                .appTheme(themeMode)
        }
    }
}
