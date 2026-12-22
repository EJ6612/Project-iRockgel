//
//  AccountApprovals.swift
//  Project iRockgel
//

import SwiftUI

extension View {
    /// Asks about a sign-in waiting for this account's approval, wherever
    /// the user is in the app (SRS R12.5). The app looks for one when it
    /// comes to the front.
    func accountApprovals() -> some View {
        modifier(AccountApprovalsModifier())
    }
}

private struct AccountApprovalsModifier: ViewModifier {
    private let manager = AccountManager.shared
    // Approvals the user put off ("Later"): not asked about again until the
    // Account screen, where they're listed.
    @State private var putOff: Set<String> = []

    private var approval: AccountAPI.Approval? {
        manager.approvals.first { !putOff.contains($0.id) }
    }

    func body(content: Content) -> some View {
        content
            .alert("Approve a Sign-in?", isPresented: Binding(
                get: { approval != nil && !manager.isBusy && !manager.isShowingAccountScreen },
                set: { _ in }
            ), presenting: approval) { approval in
                Button("Codes Match: Approve") {
                    manager.answerApproval(id: approval.id, approve: true)
                }
                Button("Decline", role: .destructive) {
                    manager.answerApproval(id: approval.id, approve: false)
                }
                Button("Later", role: .cancel) {
                    putOff.insert(approval.id)
                }
            } message: { approval in
                Text("\(ApprovalRow.who(approval)) wants to sign in to your account, from \(approval.ip ?? "an unknown address"). Approve only if it shows this code:\n\n\(approval.code)")
            }
    }
}
