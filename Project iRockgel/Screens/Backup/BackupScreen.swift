//
//  BackupScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Backup & restore (SRS R10), opened from the Profile tab (SRS R2.7):
/// back up everything to a .zip file, encryption with the phone's recovery
/// code, automatic backups to a folder, restoring, and how to share a
/// backup with someone else.
struct BackupScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.canEdit) private var canEdit

    @AppStorage(BackupKeys.encrypt) private var encrypt = true
    @AppStorage(BackupKeys.autoFrequency) private var frequency: AutoBackupFrequency = .off
    @AppStorage(BackupKeys.autoFolderName) private var folderName = ""
    @AppStorage(BackupKeys.lastAutoBackupAt) private var lastAutoBackupAt = 0.0
    @AppStorage(BackupKeys.lastAutoBackupFailed) private var lastAutoBackupFailed = false

    @State private var recoveryCode = ""
    @State private var showsCode = false
    @State private var confirmsTurningOffEncryption = false

    @State private var backupFile: BackupDocument?
    @State private var isExporting = false
    @State private var message: String?

    @State private var confirmsRestore = false
    @State private var isImporting = false
    /// Kept apart from `isImporting`: the picker turns that off as it
    /// closes, before it hands over the chosen file.
    @State private var importKind: ImportKind = .backupFile
    @State private var restoreFlow = RestoreFlow(restoreProfile: true)

    /// What the file picker is choosing.
    private enum ImportKind {
        case backupFile
        case folder
    }

    var body: some View {
        List {
            backUpSection
            encryptionSection
            automaticSection
            restoreSection
            if let state = TeamManager.shared.state, !state.removed, state.role == .partner, state.group.server != nil {
                TeamBackupsSection()
            }

            // SRS R10.7.
            Section("Sharing") {
                Text("You can send a backup file to someone else who has \(AppInfo.name), such as your partner, any way you like. They can restore it on their phone to get a copy of your plans. If it's encrypted, give them your recovery code separately.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Backup & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { recoveryCode = RecoveryCodeStore.getOrCreate() }
        .fileExporter(
            isPresented: $isExporting,
            document: backupFile,
            contentType: .zip,
            defaultFilename: BackupStore.suggestedFileName()
        ) { result in
            backupFile = nil
            if case .failure(let error) = result {
                message = "The backup couldn't be saved. \(error.localizedDescription)"
            } else {
                message = "Backup saved."
            }
        }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: importKind == .folder ? [.folder] : [.zip, .data]
        ) { result in
            guard case .success(let url) = result else { return }
            switch importKind {
            case .folder:
                if AutoBackup.setFolder(url) {
                    AutoBackup.runIfDue(container: modelContext.container)
                } else {
                    message = "\(AppInfo.name) can't save backups in that folder. Choose another."
                }
            case .backupFile:
                Task { await restoreFlow.open(url, into: modelContext) }
            }
        }
        .alert("Turn Off Encryption?", isPresented: $confirmsTurningOffEncryption) {
            Button("Turn Off", role: .destructive) { encrypt = false }
            Button("Keep Encryption", role: .cancel) {}
        } message: {
            Text("Anyone who gets a backup file made without encryption could read everything in it.")
        }
        .alert("Replace Everything?", isPresented: $confirmsRestore) {
            Button("Choose Backup") {
                importKind = .backupFile
                isImporting = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the app now will be replaced by the backup. Back up first if you might want it again.")
        }
        .alert(
            message ?? "",
            isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
        .restoreFlowAlerts(restoreFlow)
    }

    // MARK: Sections

    /// SRS R10.1.
    private var backUpSection: some View {
        Section {
            Button {
                do {
                    backupFile = BackupDocument(data: try BackupStore.makeBackup(from: modelContext))
                    isExporting = true
                } catch {
                    message = "The backup couldn't be made. \(error.localizedDescription)"
                }
            } label: {
                Label("Back Up Now", systemImage: "square.and.arrow.up")
            }
        } footer: {
            Text("A backup is a single .zip file with everything in the app: your details, schedule, vendors and checklists. Keep it somewhere safe, such as iCloud Drive or your computer.")
        }
    }

    /// SRS R10.5.
    private var encryptionSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { encrypt },
                set: { newValue in
                    // Turning encryption off is a deliberate choice (SRS R10.5b).
                    if newValue { encrypt = true } else { confirmsTurningOffEncryption = true }
                }
            )) {
                SubtitledText(
                    title: "Encrypt Backups",
                    subtitle: encrypt
                        ? "Backups can only be opened with your recovery code."
                        : "Anyone who gets a backup file can read it."
                )
            }

            if encrypt {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Recovery Code")
                        .font(.headline)
                    Text("You need this code to restore a backup on another phone, or if this one is reset. Write it down and keep it safe.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text(showsCode ? BackupCrypto.format(recoveryCode) : "••••-••••-••••-••••-••••-••••")
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                        .accessibilityLabel(showsCode
                                            ? BackupCrypto.format(recoveryCode).map(String.init).joined(separator: " ")
                                            : "Hidden")
                    HStack {
                        Button(showsCode ? "Hide" : "Show Code") { showsCode.toggle() }
                        Spacer()
                        Button("Copy") { UIPasteboard.general.string = BackupCrypto.format(recoveryCode) }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("Encryption")
        }
    }

    /// SRS R10.6.
    private var automaticSection: some View {
        Section {
            HStack {
                Label {
                    SubtitledText(title: "Backup Folder", subtitle: folderName.isEmpty ? "None chosen" : folderName)
                } icon: {
                    Image(systemName: "folder")
                }
                Spacer()
                Button(folderName.isEmpty ? "Choose" : "Change") {
                    importKind = .folder
                    isImporting = true
                }
                .buttonStyle(.borderless)
            }

            Picker("Back Up", selection: $frequency) {
                ForEach(AutoBackupFrequency.allCases) { option in
                    Text(option.rawValue).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .disabled(folderName.isEmpty)
            .onChange(of: frequency) {
                AutoBackup.runIfDue(container: modelContext.container)
            }
        } header: {
            Text("Automatic Backups")
        } footer: {
            Text(automaticStatus)
                .foregroundStyle(lastAutoBackupFailed ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
        }
    }

    private var automaticStatus: String {
        if folderName.isEmpty {
            return "Choose a folder, then how often to back up. The 5 newest automatic backups are kept."
        }
        if frequency == .off {
            return "Automatic backups are off."
        }
        if lastAutoBackupFailed {
            return "The last automatic backup failed. Check that the folder still exists, or choose another. It's tried again each time you open the app."
        }
        let schedule = "A backup is made \(frequency == .daily ? "each day" : "each week") when you open the app. The 5 newest are kept."
        guard lastAutoBackupAt > 0 else { return schedule }
        let last = Date(timeIntervalSince1970: lastAutoBackupAt).formatted(date: .abbreviated, time: .shortened)
        return "Last automatic backup: \(last). \(schedule)"
    }

    /// SRS R10.2.
    private var restoreSection: some View {
        Section {
            Button {
                confirmsRestore = true
            } label: {
                HStack {
                    Label("Restore from a Backup", systemImage: "arrow.counterclockwise")
                    if restoreFlow.isWorking {
                        Spacer()
                        ProgressView()
                    }
                }
            }
            .disabled(restoreFlow.stage != .idle || !canEdit)
        } header: {
            Text("Restore")
        } footer: {
            // A viewer's or vendor's phone can't restore over the plan (SRS R11.1d).
            Text(canEdit
                 ? "Restoring replaces everything in the app with what is in the backup."
                 : "As a viewer in a wedding team, you get the plan from the team, not from a backup.")
        }
    }
}

/// A backup file for the save dialog. Not tied to the main actor, as the
/// system writes it from another thread.
nonisolated struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.zip] }

    let data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

#Preview {
    NavigationStack {
        BackupScreen()
    }
    .modelContainer(PreviewData.container)
}

/// A partner restores the whole team's plan from one of the team cloud's
/// daily backups (SRS R11.7f).
private struct TeamBackupsSection: View {
    private let team = TeamManager.shared
    @State private var backups: [GroupAPI.CloudBackup]?
    @State private var problem: String?
    @State private var restoring: GroupAPI.CloudBackup?

    var body: some View {
        Section {
            if let backups {
                if backups.isEmpty {
                    Text("No backups yet. The server makes one each day the plan changes.")
                        .foregroundStyle(.secondary)
                }
                ForEach(backups) { backup in
                    Button {
                        restoring = backup
                    } label: {
                        HStack {
                            Text(Self.dayLabel(backup.day))
                            if !team.canOpen(backup) {
                                Spacer()
                                Text("No key").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(!team.canOpen(backup) || team.isBusy)
                }
            } else if let problem {
                Text(problem).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
            if let working = team.working {
                HStack {
                    ProgressView()
                    Text(working).padding(.leading, 8)
                }
            }
            if let problem = team.problem {
                Text(problem).foregroundStyle(.red)
            }
            if let notice = team.notice {
                Text(notice)
            }
        } header: {
            Text("Wedding Team Backups")
        } footer: {
            Text("Restoring one replaces the plan for everyone in the team, on every phone.")
        }
        .task { await load() }
        .onDisappear { team.dismissMessages() }
        .confirmationDialog(
            "Restore the backup of \(Self.dayLabel(restoring?.day))?",
            isPresented: Binding(isPresent: $restoring), titleVisibility: .visible, presenting: restoring
        ) { backup in
            Button("Restore for Everyone", role: .destructive) { team.restoreBackup(backup) }
        } message: { _ in
            Text("The plan on every phone in the team is replaced by this backup. Changes made since are lost.")
        }
    }

    private func load() async {
        do {
            backups = try await team.cloudBackups()
        } catch {
            problem = TeamManager.describe(error)
        }
    }

    private static func dayLabel(_ day: String?) -> String {
        day == nil ? "Unknown day" : TeamManager.dayText(day)
    }
}
