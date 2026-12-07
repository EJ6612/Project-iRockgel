//
//  VendorsScreen.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// The Vendors section: a scrolling list of vendor cards (SRS 3.1, 3.1.2),
/// sorted by name. Tapping a card opens the vendor's page.
struct VendorsScreen: View {
    @Environment(\.modelContext) private var modelContext
    @Query private var vendors: [Vendor]

    @State private var path = NavigationPath()
    @State private var isAddingVendor = false
    @State private var vendorToDelete: Vendor?

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if vendors.isEmpty {
                    ContentUnavailableView {
                        Label("No Vendors", systemImage: "storefront")
                    } description: {
                        Text("Tap + to add your first one.")
                    }
                } else {
                    List(vendors.sortedByName) { vendor in
                        VendorCard(vendor: vendor) {
                            path.append(vendor)
                        }
                        // No destructive role: that would remove the row
                        // before the user confirms.
                        .swipeActions {
                            Button("Delete", systemImage: "trash") {
                                vendorToDelete = vendor
                            }
                            .tint(.red)
                        }
                    }
                }
            }
            .navigationTitle("Vendors")
            .toolbar {
                // SRS 3.1.1: add a vendor.
                ToolbarItem(placement: .primaryAction) {
                    Button("Add Vendor", systemImage: "plus") {
                        isAddingVendor = true
                    }
                }
            }
            .planningDestinations()
            .sheet(isPresented: $isAddingVendor) {
                VendorEditorScreen(vendor: nil)
            }
            .confirmationDialog(
                "Delete this vendor?",
                isPresented: Binding(
                    get: { vendorToDelete != nil },
                    set: { if !$0 { vendorToDelete = nil } }
                ),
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

/// One vendor card (SRS 3.1.3): the type emoji and name, which open the
/// vendor's page, then the contact buttons and an open button.
private struct VendorCard: View {
    let vendor: Vendor
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            // SRS 3.1.3.1.1, 3.1.3.1.2. A separate button from the contact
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

            // SRS 3.1.3.1.3 to 3.1.3.1.5.
            VendorQuickActions(vendor: vendor)

            // SRS 3.1.3.1.6: open the full vendor page. VoiceOver users use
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
