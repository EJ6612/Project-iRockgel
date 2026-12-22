//
//  TeamRole.swift
//  Project iRockgel
//

import SwiftUI

/// A member's role in a wedding team's sync group (SRS R11.1a), with the
/// raw values the sync protocol uses in the roster.
nonisolated enum TeamRole: String, CaseIterable, Identifiable {
    /// One of the couple: full editing.
    case partner
    /// The Day-of Coordinator: the same editing as the partners.
    case coordinator
    /// Family or friends: sees the whole plan, can't change it.
    case viewer
    /// A hired vendor: sees only what is shared with them, can't change anything.
    case vendor

    var id: Self { self }

    /// The name shown in the app.
    var label: String {
        switch self {
        case .partner: "Partner"
        case .coordinator: "Day-of Coordinator"
        case .viewer: "Viewer"
        case .vendor: "Vendor"
        }
    }

    /// True if this role may change the plan (SRS R11.1a, R11.1d).
    var canEdit: Bool {
        self == .partner || self == .coordinator
    }

    /// The role of this phone in its team, or nil when the app is used
    /// alone. Saved under `TeamKeys.role` by joining a team.
    static func current(_ defaults: UserDefaults = .standard) -> TeamRole? {
        defaults.string(forKey: TeamKeys.role).flatMap(TeamRole.init(rawValue:))
    }
}

/// The names under which the team settings are saved in `UserDefaults`.
nonisolated enum TeamKeys {
    /// `TeamRole` raw value of this phone's member, if it's in a team.
    static let role = "team_role"
    /// The Rockgel server chosen on the Sharing screen (SRS R11.11a), or
    /// nothing for the Rockgel server.
    static let server = "team_server"
}

extension EnvironmentValues {
    /// False on a viewer's or vendor's phone, where every screen is
    /// view-only (SRS R11.1d): no adding, editing, deleting, ticking
    /// checklist items, or restoring a backup over the plan.
    @Entry var canEdit = true
}

extension View {
    /// Sets `canEdit` for the whole app from this phone's role in its team.
    func teamEditing() -> some View {
        modifier(TeamEditing())
    }
}

private struct TeamEditing: ViewModifier {
    @AppStorage(TeamKeys.role) private var role = ""

    func body(content: Content) -> some View {
        content.environment(\.canEdit, TeamRole(rawValue: role)?.canEdit ?? true)
    }
}
