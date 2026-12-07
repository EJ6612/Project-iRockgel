//
//  ThemeMode.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// The app theme the user chose on the Profile tab (SRS 6.2.1).
///
/// The raw values are what is saved, and match the Android app's.
enum ThemeMode: String, CaseIterable, Identifiable {
    case light = "Light"
    case dark = "Dark"
    case system = "System"

    var id: Self { self }

    /// The name shown in the theme picker.
    var label: String { rawValue }

    /// The interface style to force, or `.unspecified` to follow the phone.
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: .light
        case .dark: .dark
        case .system: .unspecified
        }
    }
}

extension View {
    /// Applies the saved theme to the whole app.
    ///
    /// The theme is set on every window rather than with
    /// `preferredColorScheme`, which does not always go back to following
    /// the phone after System is picked again, and misses sheets and alerts.
    func appTheme(_ themeMode: ThemeMode) -> some View {
        onChange(of: themeMode, initial: true) { _, newMode in
            for scene in UIApplication.shared.connectedScenes {
                guard let windowScene = scene as? UIWindowScene else { continue }
                for window in windowScene.windows {
                    window.overrideUserInterfaceStyle = newMode.interfaceStyle
                }
            }
        }
    }
}
