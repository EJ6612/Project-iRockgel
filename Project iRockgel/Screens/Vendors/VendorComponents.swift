//
//  VendorComponents.swift
//  Project iRockgel
//

import SwiftData
import SwiftUI

/// The vendor's type emoji in a tinted circle (SRS 3.1.3.1.2). Hidden from
/// VoiceOver, which reads the vendor's name instead.
struct VendorEmojiBadge: View {
    let emoji: String
    var size: CGFloat = 44

    var body: some View {
        Text(emoji)
            .font(.system(size: size * 0.5))
            .frame(width: size, height: size)
            .background(.tint.opacity(0.15), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Round buttons to contact or find a vendor (SRS R6.2c to R6.2e, R6.4):
/// Call opens the Phone app with the number, Text opens Messages to it, and
/// Navigate opens Maps at the address. None of them sends or calls by
/// itself: iOS asks before placing a call.
///
/// Each button only shows when the vendor has what it needs: Call needs a
/// phone number, Text a number that can receive texts, Email an address
/// (only when `showsEmail` is on), and Navigate an address.
struct VendorQuickActions: View {
    @Environment(\.openURL) private var openURL

    let vendor: Vendor
    var showsEmail = false

    /// What to say when no app could open a link, e.g. in the Simulator,
    /// which has no Phone app.
    @State private var failureMessage: String?

    var body: some View {
        HStack(spacing: 8) {
            actionButton(
                "Call \(vendor.name)",
                systemImage: "phone.fill",
                url: ContactLinks.callURL(phone: vendor.phone),
                failureMessage: "No phone app found."
            )

            if vendor.isTextable {
                actionButton(
                    "Text \(vendor.name)",
                    systemImage: "message.fill",
                    url: ContactLinks.textURL(phone: vendor.phone),
                    failureMessage: "No messaging app found."
                )
            }

            if showsEmail {
                actionButton(
                    "Email \(vendor.name)",
                    systemImage: "envelope.fill",
                    url: ContactLinks.emailURL(email: vendor.email),
                    failureMessage: "No email app found."
                )
            }

            actionButton(
                "Navigate to \(vendor.name)",
                systemImage: "map.fill",
                url: ContactLinks.mapsURL(address: vendor.address),
                failureMessage: "No maps app found."
            )
        }
        .alert(
            failureMessage ?? "",
            isPresented: Binding(isPresent: $failureMessage)
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    /// A round button that opens `url`, or nothing if `url` is nil.
    @ViewBuilder
    private func actionButton(
        _ label: String,
        systemImage: String,
        url: URL?,
        failureMessage: String
    ) -> some View {
        if let url {
            Button {
                openURL(url) { accepted in
                    if !accepted {
                        self.failureMessage = failureMessage
                    }
                }
            } label: {
                Image(systemName: systemImage)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .accessibilityLabel(label)
        }
    }
}

#Preview {
    VStack(spacing: 24) {
        VendorEmojiBadge(emoji: "📷", size: 80)
        VendorQuickActions(vendor: PreviewData.sampleVendor, showsEmail: true)
    }
    .modelContainer(PreviewData.container)
}
