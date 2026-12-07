//
//  EditorToolbar.swift
//  Project iRockgel
//

import SwiftUI

extension View {
    /// The Cancel and Save buttons every editor sheet shares.
    ///
    /// Cancel closes the sheet, first asking "Discard changes?" if there are
    /// unsaved changes. Swiping the sheet down is blocked while there are,
    /// so changes are never lost by accident. Save runs `onSave`, which
    /// saves and closes the sheet.
    ///
    /// Apply to the root view inside the sheet's `NavigationStack`.
    func editorToolbar(
        hasUnsavedChanges: Bool,
        canSave: Bool,
        discardMessage: String,
        onSave: @escaping () -> Void
    ) -> some View {
        modifier(
            EditorToolbar(
                hasUnsavedChanges: hasUnsavedChanges,
                canSave: canSave,
                discardMessage: discardMessage,
                onSave: onSave
            )
        )
    }
}

private struct EditorToolbar: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    let hasUnsavedChanges: Bool
    let canSave: Bool
    let discardMessage: String
    let onSave: () -> Void

    @State private var isShowingDiscardDialog = false

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasUnsavedChanges {
                            isShowingDiscardDialog = true
                        } else {
                            dismiss()
                        }
                    }
                    .confirmationDialog(
                        "Discard changes?",
                        isPresented: $isShowingDiscardDialog,
                        titleVisibility: .visible
                    ) {
                        Button("Discard Changes", role: .destructive) {
                            dismiss()
                        }
                        Button("Keep Editing", role: .cancel) {}
                    } message: {
                        Text(discardMessage)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: onSave)
                        .disabled(!canSave)
                }
            }
            .interactiveDismissDisabled(hasUnsavedChanges)
    }
}
