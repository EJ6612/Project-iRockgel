//
//  RestoreFlowAlerts.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

extension View {
    /// Shows a restore's questions and outcome: asking for the backup's
    /// recovery code when this phone's doesn't open it (SRS R10.5c), and
    /// saying why a backup couldn't be restored (SRS R10.4).
    func restoreFlowAlerts(_ flow: RestoreFlow) -> some View {
        modifier(RestoreFlowAlerts(flow: flow))
    }
}

private struct RestoreFlowAlerts: ViewModifier {
    @Bindable var flow: RestoreFlow
    @Environment(\.modelContext) private var modelContext
    @State private var typedCode = ""

    private var needsCode: Bool {
        if case .needsCode = flow.stage { return true }
        return false
    }

    private var wrongCode: Bool {
        flow.stage == .needsCode(wrongCode: true)
    }

    func body(content: Content) -> some View {
        content
            .alert("Enter Recovery Code", isPresented: Binding(get: { needsCode }, set: { _ in })) {
                TextField("XXXX-XXXX-XXXX-XXXX-XXXX-XXXX", text: $typedCode)
                    .textInputAutocapitalization(.characters)
                    .autocorrectionDisabled()
                    .monospaced()
                Button("Restore") {
                    let code = typedCode
                    Task { await flow.submit(code: code, into: modelContext) }
                }
                .disabled(!BackupCrypto.isValid(typedCode))
                Button("Cancel", role: .cancel) {
                    typedCode = ""
                    flow.cancelCode()
                }
            } message: {
                Text(wrongCode
                     ? "That code doesn't open this backup. Check it and try again."
                     : "This backup is encrypted. Enter the recovery code from the phone that made it.")
            }
            .alert(item: $flow.result) { outcome in
                Alert(title: Text(outcome.title), message: Text(outcome.message))
            }
            .onChange(of: flow.stage) { _, stage in
                if stage == .idle { typedCode = "" }
            }
    }
}
