//
//  VendorDetailScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// The full vendor page (SRS R6.2f, test T-R6): every detail, the
/// contact buttons and the linked checklists and events, each of which opens
/// its page. Editing happens in the editor, opened with Edit.
struct VendorDetailScreen: View {
    @Environment(\.dismiss) private var dismiss

    let vendor: Vendor

    /// False for a viewer in a wedding team, who can't change the plan (SRS R11.1d).
    @Environment(\.canEditPlan) private var canEdit
    @State private var isEditing = false
    /// Set by the editor when the vendor is deleted, so this page closes
    /// once the editor has.
    @State private var wasDeleted = false

    var body: some View {
        // The sheet sits outside the if/else, so the editor stays open while
        // it deletes the vendor and this page swaps content.
        Group {
            if vendor.isGone {
                ContentUnavailableView(
                    "Vendor Deleted",
                    systemImage: "trash",
                    description: Text("This vendor no longer exists.")
                )
            } else {
                details
            }
        }
        .navigationTitle(vendor.isGone ? "" : vendor.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if canEdit && !vendor.isGone {
                ToolbarItem(placement: .primaryAction) {
                    Button("Edit") {
                        isEditing = true
                    }
                }
            }
        }
        .sheet(isPresented: $isEditing, onDismiss: {
            if wasDeleted {
                dismiss()
            }
        }) {
            VendorEditorScreen(vendor: vendor, onDeleted: { wasDeleted = true })
        }
    }

    private var details: some View {
        List {
            // The type emoji, name and contact buttons, centred.
            Section {
                VStack(spacing: 12) {
                    VendorEmojiBadge(emoji: vendor.emoji, size: 80)

                    Text(vendor.name)
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)

                    if let type = VendorTypes.preset(for: vendor.emoji) {
                        Text(type.label)
                            .foregroundStyle(.secondary)
                    }

                    VendorQuickActions(vendor: vendor, showsEmail: true)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            // Empty details show "Not set", so the user can see what to add.
            Section("Contact") {
                DetailRow(label: "Phone", value: vendor.phone)
                if !vendor.phone.isEmpty {
                    DetailRow(label: "Can Receive Texts", value: vendor.isTextable ? "Yes" : "No")
                }
                DetailRow(label: "Email", value: vendor.email)
                DetailRow(label: "Address", value: vendor.address)
            }

            Section("Notes") {
                Text(vendor.notes.isEmpty ? "Not set" : vendor.notes)
                    .foregroundStyle(vendor.notes.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
            }

            // SRS R6.3f. Tap one to open its page.
            Section("Linked Checklists") {
                if vendor.sortedChecklists.isEmpty {
                    Text("No linked checklists.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(vendor.sortedChecklists) { checklist in
                        NavigationLink(value: checklist) {
                            SubtitledText(
                                title: checklist.title,
                                subtitle: ChecklistFormatting.dueText(for: checklist)
                            )
                        }
                    }
                }
            }

            // SRS R6.3f.
            LinkedEventsSection(events: vendor.sortedEvents)
        }
    }
}

/// One labelled detail, e.g. "Phone" above "555-0100", or "Not set".
private struct DetailRow: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(value.isEmpty ? "Not set" : value)
                .foregroundStyle(value.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        VendorDetailScreen(vendor: PreviewData.sampleVendor)
            .planningDestinations()
    }
    .modelContainer(PreviewData.container)
}
