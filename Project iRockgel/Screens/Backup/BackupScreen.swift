//
//  BackupScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Backup & Restore (SRS R10), opened from the Profile tab (SRS R2.7): back
/// up everything to a .zip file, the recovery code, automatic backups, and
/// restoring; and, while signed in, cloud backups (SRS R11.7).
struct BackupScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.canEditPlan) private var canEdit

    @AppStorage(StorageKeys.backupEncrypt) private var encryptsBackups = true
    @AppStorage(StorageKeys.autoBackupFrequency) private var frequency: AutoBackupFrequency = .off
    @AppStorage(StorageKeys.autoBackupFolder) private var folderBookmark: Data?
    @AppStorage(StorageKeys.lastAutoBackup) private var lastAutoBackupText = ""
    @AppStorage(StorageKeys.lastAutoBackupFailed) private var lastAutoBackupFailed = false

    @State private var backupFile: BackupFileDocument?
    @State private var isBackingUp = false
    @State private var isConfirmingEncryptionOff = false
    @State private var isConfirmingRestore = false
    @State private var isPickingFolder = false
    @State private var isShowingCode = false
    @State private var restorer = BackupRestorer()
    @State private var message: String?

    var body: some View {
        Form {
            // Cloud backup needs an account (SRS R11.7a): signed in, it comes first.
            if let account = AccountManager.shared.account {
                CloudBackupSection(account: account) { file, key in
                    Task { await restorer.open(file: file, accountKey: key) }
                }
            }
            backUpSection
            encryptionSection
            automaticSection
            // A viewer can't change the plan (SRS R11.1d).
            if canEdit {
                restoreSection
            }

            // SRS R10.7.
            Section("Sharing") {
                Text("You can send a backup file to someone else who has \(AppInfo.name), any way you like, such as by AirDrop, a message or email. They can restore it on their phone. With encryption on, they also need your recovery code.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Backup & Restore")
        .navigationBarTitleDisplayMode(.inline)
        .disabled(isBackingUp || restorer.isWorking)
        .overlay {
            if isBackingUp || restorer.isWorking {
                ProgressView()
                    .controlSize(.large)
            }
        }
        .fileExporter(
            isPresented: Binding(isPresent: $backupFile),
            document: backupFile,
            contentType: .zip,
            defaultFilename: BackupService.fileName()
        ) { result in
            if case .success = result {
                message = "Backup saved."
            } else {
                message = "Couldn't save the backup. Try another place."
            }
        }
        .fileImporter(isPresented: $isPickingFolder, allowedContentTypes: [.folder]) { result in
            guard case let .success(url) = result else { return }
            if AutoBackup.saveFolder(url) {
                // The first one is made straight away.
                Task { await AutoBackup.runIfDue(in: modelContext) }
            } else {
                message = "That folder can't be used. Choose another."
            }
        }
        .backupRestorer(restorer)
        .alert("Turn Off Encryption?", isPresented: $isConfirmingEncryptionOff) {
            Button("Turn Off", role: .destructive) {
                encryptsBackups = false
            }
            Button("Keep Encryption", role: .cancel) {}
        } message: {
            Text("Anyone who gets one of your backup files will be able to read everything in it: names, plans, vendors' contact details and notes.")
        }
        .alert("Replace Everything?", isPresented: $isConfirmingRestore) {
            Button("Choose Backup", role: .destructive) {
                restorer.pickFile()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything in the app now will be replaced by the backup. Back up first if you might want it again.")
        }
        .alert(message ?? "", isPresented: Binding(isPresent: $message)) {
            Button("OK", role: .cancel) {}
        }
        .onAppear {
            restorer.onDecoded = { data in
                try BackupContents.restore(data, into: modelContext, restoreProfile: true)
                message = "Backup restored."
            }
        }
    }

    // MARK: Sections

    /// SRS R10.1.
    private var backUpSection: some View {
        Section {
            Text("A backup is a single .zip file with everything in the app: your names, wedding date, theme, events, categories, vendors and checklists. Keep it somewhere safe, such as iCloud Drive.")
                .foregroundStyle(.secondary)

            Button("Back Up Now", systemImage: "square.and.arrow.down") {
                Task { await backUp() }
            }
        }
    }

    /// SRS R10.5: on by default; turning it off is a deliberate choice.
    private var encryptionSection: some View {
        Section {
            Toggle("Encrypt Backups", isOn: Binding(
                get: { encryptsBackups },
                set: { isOn in
                    if isOn {
                        encryptsBackups = true
                    } else {
                        isConfirmingEncryptionOff = true
                    }
                }
            ))

            if encryptsBackups {
                recoveryCodeRow
            }
        } header: {
            Text("Encryption")
        } footer: {
            Text(encryptsBackups
                 ? "Backups can only be opened with your recovery code."
                 : "Anyone who gets a backup file can read it.")
        }
    }

    /// SRS R10.5a: the code, shown on request.
    private var recoveryCodeRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Recovery Code")
                .font(.headline)
            Text("Write this down and keep it safe. You need it to restore an encrypted backup on another phone, or on this one after the app is deleted. Without it, an encrypted backup can't be opened, not even by the developer.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if isShowingCode {
                let code = RecoveryCode.formatted(RecoveryCodeStore.getOrCreate())
                Text(code)
                    .font(.body.monospaced().weight(.semibold))
                    .textSelection(.enabled)
                    .accessibilityLabel(code.map { String($0) }.joined(separator: " "))
            }

            HStack(spacing: 16) {
                Button(isShowingCode ? "Hide" : "Show Code") {
                    isShowingCode.toggle()
                }
                if isShowingCode {
                    Button("Copy") {
                        UIPasteboard.general.string = RecoveryCode.formatted(RecoveryCodeStore.getOrCreate())
                    }
                }
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    /// SRS R10.6.
    private var automaticSection: some View {
        Section {
            Button {
                isPickingFolder = true
            } label: {
                LabeledContent("Backup Folder") {
                    Text(folderName ?? "None Chosen")
                }
            }
            .foregroundStyle(.primary)

            Picker("Back Up", selection: $frequency) {
                ForEach(AutoBackupFrequency.allCases) { frequency in
                    Text(frequency.label).tag(frequency)
                }
            }
            .onChange(of: frequency) {
                Task { await AutoBackup.runIfDue(in: modelContext) }
                BackgroundWork.scheduleNext()
            }
        } header: {
            Text("Automatic Backups")
        } footer: {
            Text(automaticStatus)
        }
    }

    /// SRS R10.2.
    private var restoreSection: some View {
        Section {
            Text("Restoring replaces everything in the app with what is in the backup.")
                .foregroundStyle(.secondary)
            Button("Restore from a Backup", systemImage: "arrow.counterclockwise") {
                isConfirmingRestore = true
            }
        } header: {
            Text("Restore")
        }
    }

    // MARK: Helpers

    private var folderName: String? {
        _ = folderBookmark // Read so the row updates when it changes.
        return AutoBackup.folderURL()?.lastPathComponent
    }

    private var automaticStatus: String {
        if folderBookmark == nil {
            return "Choose a folder to back up to automatically. It can be in iCloud Drive or another app's storage, which then keeps a copy away from this phone."
        }
        if lastAutoBackupFailed {
            return "The last automatic backup failed. Check the folder still exists, or choose it again."
        }
        guard let last = BackupValues.date(fromTimestamp: lastAutoBackupText) else {
            return "No automatic backup yet. The newest five are kept."
        }
        let when = last.formatted(date: .abbreviated, time: .shortened)
        return "Last automatic backup: \(when). The newest five are kept. Backups are made when \(AppInfo.name) is opened, or in the background when iOS allows."
    }

    private func backUp() async {
        isBackingUp = true
        defer { isBackingUp = false }
        do {
            backupFile = BackupFileDocument(data: try await BackupService.makeBackup(from: modelContext))
        } catch {
            message = "Couldn't make the backup. Try again."
        }
    }
}

#Preview {
    NavigationStack {
        BackupScreen()
    }
    .modelContainer(PreviewData.container)
}
