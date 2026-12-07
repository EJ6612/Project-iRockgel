//
//  RootView.swift
//  Project iRockgel
//

import SwiftUI
import SwiftData

/// Shows onboarding until the couple's details are saved, then the full app
/// (SRS 5.1 and testing b.a, b.f).
///
/// Checking the saved profile, rather than a separate "onboarded" flag,
/// matches the Android app: anyone who already has a complete profile skips
/// onboarding.
struct RootView: View {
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
    }
}

#Preview {
    RootView()
        .modelContainer(PreviewData.container)
}
