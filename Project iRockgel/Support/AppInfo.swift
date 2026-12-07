//
//  AppInfo.swift
//  Project iRockgel
//

import Foundation

/// Details shown in the About section of the Profile tab (SRS 6.3).
enum AppInfo {
    /// SRS 6.3.1.
    static let developerName = "Elijah Dodge"

    /// SRS 6.3.4: the iOS app's repository.
    static let repositoryURL = URL(string: "https://github.com/EJ6612/Project-iRockgel")!

    static let privacyPolicyURL =
        URL(string: "https://github.com/EJ6612/Project-iRockgel/blob/main/PrivacyPolicy.md")!

    /// SRS 6.3.2: the name shown under the app icon.
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Project Rockgel"
    }

    /// SRS 6.3.3: e.g. "1.0". Set as the Version in the app target's settings,
    /// so it never needs updating here.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "Unknown"
    }

    /// The build number, e.g. "1", from the Build field in the target's settings.
    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
    }
}
