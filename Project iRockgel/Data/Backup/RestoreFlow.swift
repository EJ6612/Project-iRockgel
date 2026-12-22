//
//  RestoreFlow.swift
//  Project iRockgel
//

import Foundation
import Observation
import SwiftData

/// Restoring a backup file, from setup (SRS R2.2) or the Backup & restore
/// screen (SRS R10.2): reads the file, opens it with this phone's recovery
/// code or asks for the backup's own (SRS R10.5c), checks everything, then
/// replaces everything in the app. Any problem is reported with its reason
/// and changes nothing (SRS R10.4).
@MainActor
@Observable
final class RestoreFlow {
    enum Stage: Equatable {
        case idle
        case working
        /// The backup is encrypted and this phone's code doesn't open it.
        /// `wrongCode` is true after the user typed one that didn't either.
        case needsCode(wrongCode: Bool)
    }

    private(set) var stage: Stage = .idle

    /// The outcome to show: the reason it failed, or that it worked.
    var result: Outcome?

    struct Outcome: Identifiable, Equatable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// Also restore the names and wedding date. Off during setup, which
    /// fills them into the form instead.
    let restoreProfile: Bool

    /// Called after a restore, with what was restored.
    var onRestored: ((BackupContents) -> Void)?

    /// What the user is told once a restore worked.
    let successMessage: String

    private var opened: OpenedBackup?

    init(restoreProfile: Bool, successMessage: String = "Everything in the app now matches the backup.") {
        self.restoreProfile = restoreProfile
        self.successMessage = successMessage
    }

    var isWorking: Bool { stage == .working }

    /// Restores the backup file at `url`, which the user picked.
    func open(_ url: URL, into context: ModelContext) async {
        guard stage == .idle else { return }
        stage = .working
        let accessing = url.startAccessingSecurityScopedResource()
        let file = try? Data(contentsOf: url, options: .mappedIfSafe)
        if accessing { url.stopAccessingSecurityScopedResource() }

        do {
            guard let file else { throw RestoreProblem.damaged }
            let opened = try BackupArchive.read(file)
            self.opened = opened
            // Most backups are restored on the phone that made them, or after
            // its code was carried over, so try this phone's code first.
            await decodeAndRestore(opened, code: opened.isEncrypted ? RecoveryCodeStore.read() : nil,
                                   typed: false, into: context)
        } catch {
            fail(error)
        }
    }

    /// Tries the recovery code the user typed.
    func submit(code: String, into context: ModelContext) async {
        guard let opened, case .needsCode = stage else { return }
        stage = .working
        await decodeAndRestore(opened, code: code, typed: true, into: context)
    }

    /// The user gave up on entering a code. Nothing changed.
    func cancelCode() {
        opened = nil
        stage = .idle
    }

    private func decodeAndRestore(_ opened: OpenedBackup, code: String?, typed: Bool, into context: ModelContext) async {
        do {
            // Let the progress show before the key is worked out.
            await Task.yield()
            let data = try opened.decode(recoveryCode: code)
            // The typed code works: it becomes this phone's code (SRS R10.5c),
            // so the user only has one code to keep.
            if typed, let code { RecoveryCodeStore.save(code) }

            let contents = try BackupContents(data)
            try BackupStore.restore(contents, restoreProfile: restoreProfile, in: context)
            self.opened = nil
            stage = .idle
            result = Outcome(title: "Backup Restored", message: successMessage)
            onRestored?(contents)
        } catch RestoreProblem.wrongRecoveryCode {
            stage = .needsCode(wrongCode: typed)
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        opened = nil
        stage = .idle
        let problem = error as? RestoreProblem ?? .damaged
        result = Outcome(title: "Can't Restore This Backup", message: problem.message(appName: AppInfo.name))
    }
}
