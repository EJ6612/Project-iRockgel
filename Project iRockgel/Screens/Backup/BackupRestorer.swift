//
//  BackupRestorer.swift
//  Project iRockgel
//

import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Opens a backup file the user picks (SRS R10.2): reads it, tries this
/// phone's recovery code, asks for the backup's code if that doesn't open
/// it (SRS R10.5c), and says why when it can't be restored (SRS R10.4).
///
/// It only reads: what to do with the data is up to `onDecoded`, so the
/// Backup & Restore screen and setup can share it.
@Observable
final class BackupRestorer {
    var isPickingFile = false
    var isWorking = false

    /// The backup waiting for its recovery code, while the code is asked for.
    var backupNeedingCode: OpenedBackup?
    var typedCode = ""
    /// True after a typed code didn't open the backup.
    var typedCodeWasWrong = false

    /// Why the last backup couldn't be restored, shown in an alert.
    var problem: RestoreProblem?

    /// Called with the backup's data once it has been read.
    @ObservationIgnored var onDecoded: (BackupData) async throws -> Void = { _ in }

    /// Opens the file picker.
    func pickFile() {
        problem = nil
        isPickingFile = true
    }

    /// Reads the file the user picked.
    func handlePick(_ result: Result<URL, Error>) {
        guard case let .success(url) = result else { return }
        Task { await open(url) }
    }

    private func open(_ url: URL) async {
        isWorking = true
        defer { isWorking = false }

        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing {
                url.stopAccessingSecurityScopedResource()
            }
        }
        guard let file = try? Data(contentsOf: url) else {
            problem = .damaged
            return
        }
        // A cloud backup saved as a file opens with the signed-in account's key.
        await open(file: file, accountKey: CloudBackup.accountBackupKey)
    }

    /// Reads a backup file's contents, e.g. one downloaded from the cloud.
    func open(file: Data, accountKey: Data? = nil) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let backup = try await BackupService.open(file)
            await decode(backup, typedCode: nil, accountKey: accountKey)
        } catch {
            problem = error as? RestoreProblem ?? .damaged
        }
    }

    /// Tries the code the user typed.
    func submitCode() {
        guard let backup = backupNeedingCode else { return }
        let code = typedCode
        backupNeedingCode = nil
        Task { await decode(backup, typedCode: code, accountKey: nil) }
    }

    func cancelCode() {
        backupNeedingCode = nil
        typedCode = ""
        typedCodeWasWrong = false
    }

    private func decode(_ backup: OpenedBackup, typedCode: String?, accountKey: Data?) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let data = try await BackupService.decode(backup, typedCode: typedCode, accountKey: accountKey)
            self.typedCode = ""
            typedCodeWasWrong = false
            try await onDecoded(data)
        } catch RestoreProblem.wrongRecoveryCode {
            // Ask for the backup's own code; say so if one was typed.
            typedCodeWasWrong = typedCode != nil
            self.typedCode = ""
            backupNeedingCode = backup
        } catch {
            problem = error as? RestoreProblem ?? .damaged
        }
    }
}

extension View {
    /// Adds the file picker, the recovery code prompt and the problem
    /// alert for `restorer`.
    func backupRestorer(_ restorer: BackupRestorer) -> some View {
        modifier(BackupRestorerModifier(restorer: restorer))
    }
}

private struct BackupRestorerModifier: ViewModifier {
    @Bindable var restorer: BackupRestorer

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $restorer.isPickingFile,
                allowedContentTypes: [.zip, .data]
            ) { result in
                restorer.handlePick(result)
            }
            .alert(
                "Enter Recovery Code",
                isPresented: Binding(
                    get: { restorer.backupNeedingCode != nil },
                    set: { isShown in
                        if !isShown {
                            restorer.backupNeedingCode = nil
                        }
                    }
                )
            ) {
                TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $restorer.typedCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .font(.body.monospaced())
                Button("Restore") {
                    restorer.submitCode()
                }
                .disabled(!RecoveryCode.isValid(restorer.typedCode))
                Button("Cancel", role: .cancel) {
                    restorer.cancelCode()
                }
            } message: {
                if restorer.typedCodeWasWrong {
                    Text("That code doesn't open this backup. Enter the recovery code from the phone that made it.")
                } else {
                    Text("This backup is encrypted. Enter the recovery code from the phone that made it.")
                }
            }
            .alert(
                "Can't Restore Backup",
                isPresented: Binding(isPresent: $restorer.problem),
                presenting: restorer.problem
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(problem.message)
            }
    }
}

/// A backup file for the "save to Files" sheet.
nonisolated struct BackupFileDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.zip]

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
