//
//  VendorsScreen.swift
//  Project iRockgel
//

import SwiftUI

/// The Vendors section: the list of vendor cards (SRS 3).
struct VendorsScreen: View {
    var body: some View {
        NavigationStack {
            // Placeholder until this section is built.
            ContentUnavailableView(
                "Vendors",
                systemImage: "storefront",
                description: Text("Coming soon.")
            )
            .navigationTitle("Vendors")
        }
    }
}

#Preview {
    VendorsScreen()
}
