//
//  RootView.swift
//  Project iRockgel
//

import SwiftUI
import SwiftData

/// Shows onboarding until the couple's details are saved, then the full app
/// (SRS R2.1 and test T-R2).
///
/// Checking the saved profile, rather than a separate "onboarded" flag,
/// matches the Android app: anyone who already has a complete profile skips
/// onboarding.
struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(StorageKeys.partnerOneName) private var partnerOneName = ""
    @AppStorage(StorageKeys.partnerTwoName) private var partnerTwoName = ""
    @AppStorage(StorageKeys.weddingDate) private var weddingDateText = ""

    private var hasCompleteProfile: Bool {
        UserProfile(
            partnerOneName: partnerOneName,
            partnerTwoName: partnerTwoName,
            weddingDate: DayText.date(from: weddingDateText)
        ).isComplete
    }

    var body: some View {
        Group {
            if hasCompleteProfile {
                ContentView()
                    .transition(.opacity)
            } else {
                OnboardingScreen()
                    .transition(.opacity)
            }
        }
        .animation(.default, value: hasCompleteProfile)
        // An automatic backup that is due is made when the app opens or
        // comes back to the front (SRS R10.6), as iOS runs background work
        // only now and then.
        .onChange(of: scenePhase, initial: true) { _, phase in
            guard phase == .active, hasCompleteProfile else { return }
            Task {
                await AutoBackup.runIfDue(in: modelContext)
                BackgroundWork.scheduleNext()
            }
        }
    }
}

#Preview {
    RootView()
        .modelContainer(PreviewData.container)
}
