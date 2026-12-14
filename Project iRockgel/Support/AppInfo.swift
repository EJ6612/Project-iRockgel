//
//  AppInfo.swift
//  Project iRockgel
//

import Foundation

/// Details shown in the About section of the Profile tab (SRS R2.6).
/// Usable from any thread: backups write the version in the background.
nonisolated enum AppInfo {
    /// SRS R2.6a.
    static let developerName = "Elijah Dodge"

    /// SRS R2.6d: the iOS app's repository.
    static let repositoryURL = URL(string: "https://github.com/EJ6612/Project-iRockgel")!

    static let privacyPolicyURL =
        URL(string: "https://github.com/EJ6612/Project-iRockgel/blob/main/PrivacyPolicy.md")!

    /// SRS R2.6b: the name shown under the app icon.
    static var name: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String
            ?? "Project Rockgel"
    }

    /// SRS R2.6c: e.g. "1.0". Set as the Version in the app target's settings,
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
