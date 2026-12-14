//
//  VendorsScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// The Vendors section: a scrolling list of vendor cards (SRS R6.1),
/// sorted by name. Tapping a card opens the vendor's page.
struct VendorsScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var vendors: [Vendor]

    @State private var path = NavigationPath()
    @State private var isAddingVendor = false
    /// False for a viewer in a wedding team, who can't change the plan (SRS R11.1d).
    @Environment(\.canEditPlan) private var canEdit
    @State private var vendorToDelete: Vendor?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if vendors.isEmpty {
                    ContentUnavailableView {
                        Label("No Vendors", systemImage: "storefront")
                    } description: {
                        Text(canEdit ? "Tap + to add your first one." : "The couple hasn't added any yet.")
                    }
                } else {
                    List(vendors.sortedByName) { vendor in
                        VendorCard(vendor: vendor) {
                            path.append(vendor)
                        }
                        // No destructive role: that would remove the row
                        // before the user confirms.
                        .swipeActions {
                            if canEdit {
                                Button("Delete", systemImage: "trash") {
                                    vendorToDelete = vendor
                                }
                                .tint(.red)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Vendors")
            .toolbar {
                // SRS R6.1: add a vendor.
                if canEdit {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Vendor", systemImage: "plus") {
                            isAddingVendor = true
                        }
                    }
                }
            }
            .planningDestinations()
            .sheet(isPresented: $isAddingVendor) {
                VendorEditorScreen(vendor: nil)
            }
            .confirmationDialog(
                "Delete this vendor?",
                isPresented: Binding(isPresent: $vendorToDelete),
                titleVisibility: .visible,
                presenting: vendorToDelete
            ) { vendor in
                Button("Delete Vendor", role: .destructive) {
                    VendorStore.delete(vendor, in: modelContext)
                }
            } message: { vendor in
                Text("“\(vendor.name)” will be deleted. This can't be undone.")
            }
        }
    }
}

/// One vendor card (SRS R6.2): the type emoji and name, which open the
/// vendor's page, then the contact buttons and an open button.
private struct VendorCard: View {
    let vendor: Vendor
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // SRS R6.2a, R6.2b. A separate button from the contact
            // buttons, so each does only its own thing when tapped.
            Button(action: onOpen) {
                HStack(spacing: 12) {
                    VendorEmojiBadge(emoji: vendor.emoji)
                    Text(vendor.name)
                        .font(.headline)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the vendor's page")

            // SRS R6.2c to R6.2e.
            VendorQuickActions(vendor: vendor)

            // SRS R6.2f: open the full vendor page. VoiceOver users use
            // the name button above instead.
            Button(action: onOpen) {
                Image(systemName: "chevron.right")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    VendorsScreen()
        .modelContainer(PreviewData.container)
}
