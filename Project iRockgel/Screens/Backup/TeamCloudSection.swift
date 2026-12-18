//
//  TeamCloudSection.swift
//  Project iRockgel
//

import SwiftUI

/// The wedding team's cloud (SRS R11.7), at the top of Backup & Restore
/// while in a team: where the plan is kept, and the server's daily backups
/// of it, which a partner can restore for the whole team (SRS R11.7f).
struct TeamCloudSection: View {
    let server: String

    @Environment(\.canEditPlan) private var canEdit

    private let teams = TeamManager.shared

    @State private var backups: [TeamManager.TeamBackup]?
    @State private var loadFailed = false
    @State private var isRestoring = false
    @State private var confirming: TeamManager.TeamBackup?

    private var mayRestore: Bool { canEdit && teams.canRestoreBackups }

    var body: some View {
        Section {
            Text(
                "Your wedding team's plan is kept on \(serverName(server)), encrypted so only your team can read "
                    + "it. A new phone in the team gets the plan from there. The server also keeps a backup of it "
                    + "from each of the last three days it changed."
            )
            .foregroundStyle(.secondary)

            if loadFailed {
                Text("Couldn't get the backups. Check your connection.")
                    .foregroundStyle(.secondary)
                Button("Try Again", systemImage: "arrow.clockwise") {
                    Task { await load() }
                }
            } else if let backups {
                if backups.isEmpty {
                    Text("No backups yet. The server makes the first at the end of a day the plan changed.")
                        .foregroundStyle(.secondary)
                }
                ForEach(backups) { item in
                    row(item)
                }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Getting the backups…")
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Team Cloud")
        } footer: {
            Text(
                mayRestore
                    ? "Restoring a backup puts the plan back to that day for everyone in the team."
                    : "Only the couple can restore a backup for the team."
            )
        }
        .disabled(isRestoring)
        .task { await load() }
        .alert(
            "Restore for the Whole Team?",
            isPresented: Binding(isPresent: $confirming),
            presenting: confirming
        ) { item in
            Button("Restore for Everyone", role: .destructive) {
                Task { await restore(item) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text(
                "The plan goes back to how it was on \(Self.dayText(item.backup.day)), on every phone in your "
                    + "wedding team, not just this one. Changes made since then are lost. Back up first if you "
                    + "might want them again."
            )
        }
        .sharingMessages(problem: teams.problem, notice: teams.notice) { teams.dismissProblem() }
    }

    @ViewBuilder
    private func row(_ item: TeamManager.TeamBackup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.dayText(item.backup.day))
                Text(ByteCountFormatter.string(fromByteCount: item.backup.sizeBytes, countStyle: .file))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if !item.canOpen {
                    Text("From before someone left the team: can't be restored")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if mayRestore && item.canOpen {
                Button("Restore") { confirming = item }
                    .buttonStyle(.borderless)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        loadFailed = false
        do {
            backups = try await teams.cloudBackups()
        } catch {
            loadFailed = true
        }
    }

    private func restore(_ item: TeamManager.TeamBackup) async {
        isRestoring = true
        defer { isRestoring = false }
        if await teams.restoreBackup(item.backup) {
            await load()
        }
    }

    /// A backup's UTC day, "2026-12-06", as a long date, e.g. "December 6, 2026".
    static func dayText(_ day: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let date = formatter.date(from: day) else { return day }
        let long = DateFormatter()
        long.timeZone = TimeZone(identifier: "UTC")
        long.dateStyle = .long
        long.timeStyle = .none
        return long.string(from: date)
    }
}
