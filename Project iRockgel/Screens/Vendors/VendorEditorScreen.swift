//
//  VendorEditorScreen.swift
//  Project iRockgel
//

import Foundation
import SwiftData
import SwiftUI

/// The sheet for adding a new vendor or editing one (SRS 3.2.1, 3.2.3,
/// 3.2.4): name, type emoji, contact details, linked checklists and notes.
///
/// Like the other editors, nothing is saved until Save is tapped, and
/// cancelling with unsaved changes asks first.
///
/// TODO: linked events (SRS 3.2.4.6), once the Schedule tab is built.
struct VendorEditorScreen: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Query private var checklists: [Checklist]

    /// The vendor being edited, or nil for a new one.
    private let vendor: Vendor?
    private let onDeleted: () -> Void

    /// The draft as it was when the sheet opened, to spot unsaved changes.
    @State private var originalDraft: VendorDraft
    @State private var draft: VendorDraft

    /// What the user is typing in the "Other emoji" field.
    @State private var otherEmojiText = ""
    @State private var isShowingDiscardDialog = false
    @State private var isShowingDeleteDialog = false
    @FocusState private var isNameFocused: Bool

    /// - Parameters:
    ///   - vendor: the vendor to edit, or nil to add a new one.
    ///   - onDeleted: called after the vendor is deleted.
    init(vendor: Vendor?, onDeleted: @escaping () -> Void = {}) {
        self.vendor = vendor
        self.onDeleted = onDeleted

        // A deleted vendor can't be read. This sheet can be rebuilt just
        // after it deletes the vendor, so that case gets an empty draft.
        let draft = vendor.flatMap { $0.isGone ? nil : VendorDraft(vendor: $0) } ?? VendorDraft()
        _originalDraft = State(initialValue: draft)
        _draft = State(initialValue: draft)
    }

    private var isNewVendor: Bool {
        vendor == nil
    }

    private var hasUnsavedChanges: Bool {
        draft != originalDraft
    }

    var body: some View {
        NavigationStack {
            Form {
                // SRS 3.2.4.1: required.
                Section("Name") {
                    TextField("Name", text: $draft.name)
                        .focused($isNameFocused)
                        .textContentType(.organizationName)
                        .textInputAutocapitalization(.words)
                }

                typeSection
                contactSection
                linkedChecklistsSection

                // SRS 3.2.4.8.
                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...)
                }

                // SRS 3.2.2: delete (editing only).
                if !isNewVendor {
                    Section {
                        Button("Delete Vendor", role: .destructive) {
                            isShowingDeleteDialog = true
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(isNewVendor ? "New Vendor" : "Edit Vendor")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel)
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
                            Text("Your changes to this vendor will not be saved.")
                        }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!draft.isValid)
                }
            }
            .confirmationDialog(
                "Delete this vendor?",
                isPresented: $isShowingDeleteDialog,
                titleVisibility: .visible
            ) {
                Button("Delete Vendor", role: .destructive, action: delete)
            } message: {
                Text("This can't be undone.")
            }
            .onAppear {
                if isNewVendor {
                    isNameFocused = true
                }
            }
            .onChange(of: otherEmojiText) { _, newText in
                // Keep only an emoji, then clear the field for the next one.
                guard !newText.isEmpty else { return }
                if let emoji = VendorTypes.lastEmoji(in: newText) {
                    draft.emoji = emoji
                }
                otherEmojiText = ""
            }
        }
        // Swiping the sheet down would lose unsaved changes, so it is
        // blocked while there are any. Cancel asks first instead.
        .interactiveDismissDisabled(hasUnsavedChanges)
    }

    /// SRS 3.2.4.2: the type emoji, from the suggestions or any emoji.
    private var typeSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(VendorTypes.presets) { type in
                    let isSelected = type.emoji == draft.emoji
                    Button {
                        draft.emoji = type.emoji
                    } label: {
                        VStack(spacing: 2) {
                            Text(type.emoji)
                                .font(.title2)
                            Text(type.label)
                                .font(.caption)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .background(
                            isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.fill.tertiary),
                            in: RoundedRectangle(cornerRadius: 10)
                        )
                        .overlay {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(.tint, lineWidth: 2)
                            }
                        }
                    }
                    // Borderless, so each button in the grid takes its own taps.
                    .buttonStyle(.borderless)
                    .foregroundStyle(.primary)
                    .accessibilityLabel(type.label)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 4)

            HStack {
                TextField("Or type any emoji", text: $otherEmojiText)
                Text(draft.emoji)
                    .font(.title2)
                    .accessibilityLabel("Chosen emoji: \(draft.emoji)")
            }
        } header: {
            Text("Type")
        }
    }

    /// SRS 3.2.4.3 to 3.2.4.5.
    private var contactSection: some View {
        Section("Contact") {
            TextField("Phone number", text: $draft.phone)
                .keyboardType(.phonePad)
                .textContentType(.telephoneNumber)

            // Controls the Text button (SRS 3.1.3.1.4).
            if !draft.phone.trimmed.isEmpty {
                Toggle("Accepts Text Messages", isOn: $draft.isTextable)
            }

            TextField("Email", text: $draft.email)
                .keyboardType(.emailAddress)
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            TextField("Address", text: $draft.address, axis: .vertical)
                .textContentType(.fullStreetAddress)
                .lineLimit(1...4)
        }
    }

    /// SRS 3.2.4.7: tick the checklists to link.
    private var linkedChecklistsSection: some View {
        Section("Linked Checklists") {
            if checklists.isEmpty {
                Text("No checklists yet. Add them in the Checklists tab to link them here.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(checklists.sortedByTitle) { checklist in
                    LinkToggleRow(
                        title: checklist.title,
                        isLinked: draft.linkedChecklistIDs.contains(checklist.id)
                    ) {
                        draft.toggleLink(to: checklist)
                    }
                }
            }
        }
    }

    private func cancel() {
        if hasUnsavedChanges {
            isShowingDiscardDialog = true
        } else {
            dismiss()
        }
    }

    private func save() {
        let target: Vendor
        if let vendor {
            target = vendor
        } else {
            target = Vendor(name: "")
            modelContext.insert(target)
        }

        draft.apply(to: target, checklists: checklists)
        try? modelContext.save()
        dismiss()
    }

    private func delete() {
        guard let vendor else { return }
        // Told first, so the vendor's page knows to close too.
        onDeleted()
        VendorStore.delete(vendor, in: modelContext)
        dismiss()
    }
}

#Preview("New") {
    VendorEditorScreen(vendor: nil)
        .modelContainer(PreviewData.container)
}

#Preview("Edit") {
    VendorEditorScreen(vendor: PreviewData.sampleVendor)
        .modelContainer(PreviewData.container)
}
