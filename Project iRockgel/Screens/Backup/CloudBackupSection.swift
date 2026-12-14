//
//  CloudBackupSection.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// Cloud backup to the account's server (SRS R11.7), at the top of Backup &
/// Restore while signed in: on or off with consent, how often, back up now,
/// restoring one, and deleting them all.
struct CloudBackupSection: View {
    let account: AccountState
    /// Restores a downloaded cloud backup like a file.
    let restore: (_ file: Data, _ key: Data) -> Void

    @Environment(\.modelContext) private var modelContext
    @Environment(\.canEditPlan) private var canEdit

    @AppStorage(StorageKeys.cloudBackupOn) private var isOn = false
    @AppStorage(StorageKeys.cloudBackupFrequency) private var frequency: AutoBackupFrequency = .daily
    @AppStorage(StorageKeys.lastCloudBackup) private var lastBackupText = ""
    @AppStorage(StorageKeys.lastCloudBackupFailed) private var lastFailed = false

    @State private var isWorking = false
    @State private var askingConsent = false
    @State private var confirmingRestore = false
    @State private var confirmingDelete = false
    @State private var choosingBackup = false
    @State private var message: String?

    var body: some View {
        Section {
            Text(
                "Signing in to your account on a new phone doesn't bring back your plan by itself: your account "
                    + "doesn't hold it. A cloud backup does. It keeps a copy of everything in your account, encrypted "
                    + "on this phone so the server can't read it, ready to restore on any phone you sign in on."
            )
            .foregroundStyle(.secondary)

            Toggle(isOn: Binding(
                get: { isOn },
                set: { on in
                    if on {
                        askingConsent = true
                    } else {
                        CloudBackup.setOn(false)
                    }
                }
            )) {
                VStack(alignment: .leading) {
                    Text("Back Up to the Cloud")
                    Text("To \(serverName(account.server)), as \(account.username)")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if isOn {
                Picker("Back Up", selection: Binding(
                    get: { frequency },
                    set: { CloudBackup.setFrequency($0) }
                )) {
                    ForEach(AutoBackupFrequency.allCases) { frequency in
                        Text(frequency.label).tag(frequency)
                    }
                }
                Button(isWorking ? "Backing Up…" : "Back Up to the Cloud Now", systemImage: "icloud.and.arrow.up") {
                    Task { await backUpNow() }
                }
                .disabled(isWorking)
            }

            // SRS R11.7c: one of the account's cloud backups. Not for a viewer, who can't change the plan.
            if canEdit {
                Button("Restore from the Cloud", systemImage: "icloud.and.arrow.down") {
                    confirmingRestore = true
                }
                .disabled(isWorking)
            }
            Button("Delete All Cloud Backups", role: .destructive) {
                confirmingDelete = true
            }
            .disabled(isWorking)
        } header: {
            Text("Cloud Backup")
        } footer: {
            Text(status)
                .foregroundStyle(isOn && lastFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
        .sheet(isPresented: $askingConsent) {
            CloudBackupConsentSheet(server: account.server) {
                CloudBackup.setOn(true)
                Task { await CloudBackup.runIfDue(in: modelContext) }
            }
        }
        .sheet(isPresented: $choosingBackup) {
            CloudBackupPickerSheet { file, key in restore(file, key) }
        }
        .alert("Replace Everything?", isPresented: $confirmingRestore) {
            Button("Choose Backup", role: .destructive) { choosingBackup = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the app now will be replaced by the cloud backup you choose. Back up first if you might want it again.")
        }
        .alert("Delete All Cloud Backups?", isPresented: $confirmingDelete) {
            Button("Delete All", role: .destructive) { Task { await deleteAll() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(
                "Every backup of your account on the server is deleted. A new phone can then only get your plan "
                    + "from another phone in your team, or from a backup file."
                    + (isOn ? " Cloud backup stays on and makes a new one next time." : "")
            )
        }
        .alert(message ?? "", isPresented: Binding(isPresent: $message)) {
            Button("OK", role: .cancel) {}
        }
    }

    /// One line on how cloud backups are going.
    private var status: String {
        let lastDate: Date? = BackupValues.date(fromTimestamp: lastBackupText)
        let last: String? = lastDate?.formatted(date: .abbreviated, time: .shortened)
        if !isOn {
            var text = "Off. "
            if let last { text += "Your last cloud backup was \(last). " }
            return text + "The server keeps your account's three newest backups."
        }
        if lastFailed {
            return "The last cloud backup failed. It tries again at the next one, or tap Back Up to the Cloud Now."
        }
        let schedule: String = switch frequency {
        case .daily: "Backs up every day, when \(AppInfo.name) is opened or iOS gives it time in the background."
        case .weekly: "Backs up every week, when \(AppInfo.name) is opened or iOS gives it time in the background."
        case .off: "Backs up only when you tap Back Up to the Cloud Now."
        }
        let lastText: String = if let last { "Last cloud backup: \(last). " } else { "No cloud backup yet. " }
        return lastText + schedule + " The newest three are kept."
    }

    private func backUpNow() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await CloudBackup.backUpNow(from: modelContext)
            message = "Backed up to the cloud."
        } catch {
            message = (error as? CloudBackupError)?.message ?? "Couldn't make the cloud backup. Try again later."
        }
    }

    private func deleteAll() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await CloudBackup.deleteAll()
            message = "All cloud backups were deleted."
        } catch {
            message = (error as? CloudBackupError)?.message ?? "Couldn't delete the cloud backups. Try again later."
        }
    }
}

/// The consent screen for cloud backup (SRS R14.5, R11.7a, R11.7g): names the
/// server, says what it receives, and warns that an account whose password
/// and recovery code are both lost can't be recovered, with its backups.
struct CloudBackupConsentSheet: View {
    let server: String
    let onAgree: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Backups of everything in the app go to \(serverName(server)), in your account. Each is "
                            + "encrypted on this phone with a key only your account has, so the server can't read "
                            + "your plan. It does see when you back up, and how big each backup is."
                    )
                    Text("To restore one on a new phone, sign in to your account there, then choose \"Restore from the Cloud\".")
                    Text(
                        "If you lose both your password and your recovery code, nobody can get your account or its "
                            + "backups back, not even the developer."
                    )
                    .foregroundStyle(.red)
                    PolicyLinks(server: server)
                }
                Section {
                    Button("Agree and Turn On") {
                        dismiss()
                        onAgree()
                    }
                }
            }
            .navigationTitle("Turn On Cloud Backup?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// The account's cloud backups by date, with the device that made each, to
/// choose one to restore (SRS R11.7c). Shared with setup.
struct CloudBackupPickerSheet: View {
    /// Called with the downloaded file and the account's backup key.
    let onPick: (_ file: Data, _ key: Data) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var backups: [CloudAPI.BackupInfo]?
    @State private var problem: String?
    @State private var downloading: String?

    var body: some View {
        NavigationStack {
            List {
                if let problem {
                    Text(problem)
                    Button("Try Again") { Task { await load() } }
                } else if let backups {
                    if backups.isEmpty {
                        Text(
                            "Your account has no cloud backups. Turn on cloud backup on the phone that has your plan, "
                                + "under Profile, Backup & Restore."
                        )
                    }
                    ForEach(backups) { backup in
                        Button {
                            Task { await pick(backup) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(serverTimeText(backup.createdAt) ?? backup.createdAt)
                                    Text("\(backup.device.isEmpty ? "Unknown device" : backup.device) · \(sizeText(backup.sizeBytes))")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if downloading == backup.id { ProgressView() }
                            }
                        }
                        .foregroundStyle(.primary)
                        .disabled(downloading != nil)
                    }
                } else {
                    HStack(spacing: 12) {
                        ProgressView()
                        Text("Getting your account's backups…")
                    }
                }
            }
            .navigationTitle("Choose a Cloud Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .task { await load() }
        }
    }

    private func load() async {
        problem = nil
        do {
            backups = try await CloudBackup.list()
        } catch {
            problem = (error as? CloudBackupError)?.message ?? "Couldn't get your cloud backups. Try again later."
        }
    }

    private func pick(_ backup: CloudAPI.BackupInfo) async {
        downloading = backup.id
        defer { downloading = nil }
        do {
            let (file, key) = try await CloudBackup.download(backup.id)
            dismiss()
            onPick(file, key)
        } catch {
            problem = (error as? CloudBackupError)?.message ?? "Couldn't download that backup. Try again later."
        }
    }

    private func sizeText(_ bytes: Int64) -> String {
        bytes >= 1024 * 1024
            ? String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
            : "\((bytes + 1023) / 1024) KB"
    }
}
