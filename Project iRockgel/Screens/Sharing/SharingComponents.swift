//
//  SharingComponents.swift
//  Project iRockgel
//

import SwiftUI

/// A 6-digit code both phones show, to compare before approving (SRS R11.2d, R12.5).
struct CodeText: View {
    let code: String

    var body: some View {
        Text(spaced)
            .font(.largeTitle.monospacedDigit().weight(.semibold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .accessibilityLabel(code.map(String.init).joined(separator: " "))
            .textSelection(.enabled)
    }

    // "123 456", easier to read aloud.
    private var spaced: String {
        guard code.count == 6 else { return code }
        return String(code.prefix(3)) + " " + String(code.suffix(3))
    }
}

/// The server's privacy policy and terms of use (SRS R14.5).
struct PolicyLinks: View {
    let server: String
    var info: CloudAPI.Info?

    var body: some View {
        HStack(spacing: 16) {
            if let url = URL(string: info?.privacyPolicy ?? (server + "/privacy")) {
                Link("Privacy Policy", destination: url)
            }
            if let url = URL(string: info?.termsOfUse ?? (server + "/terms")) {
                Link("Terms of Use", destination: url)
            }
        }
        .font(.subheadline)
    }
}

/// A problem or notice from a sharing step, shown as an alert.
struct SharingMessageAlert: ViewModifier {
    let problem: String?
    let notice: String?
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        content.alert(
            problem == nil ? "Done" : "Something Went Wrong",
            isPresented: Binding(get: { (problem ?? notice) != nil }, set: { if !$0 { dismiss() } })
        ) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text(problem ?? notice ?? "")
        }
    }
}

extension View {
    func sharingMessages(problem: String?, notice: String?, dismiss: @escaping () -> Void) -> some View {
        modifier(SharingMessageAlert(problem: problem, notice: notice, dismiss: dismiss))
    }
}

/// What a team role is called.
extension Role {
    /// "Partner", "Day-of Coordinator", "Viewer".
    var name: String { title }

    /// What someone in the role can do, for the invite menu.
    var inviteDetail: String {
        switch self {
        case .partner: "Your partner: plans with you."
        case .coordinator: "Edits the plan with you, e.g. on the day."
        case .viewer: "Family or friends: can see the plan, not change it."
        case .vendor: "A vendor: sees what concerns them."
        }
    }
}

/// A date and time from the server, e.g. "Dec 6, 2026 at 3:30 PM"; nil if it can't be read.
func serverTimeText(_ iso: String) -> String? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = formatter.date(from: iso) ?? {
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)
    }()
    return date?.formatted(date: .abbreviated, time: .shortened)
}

/// A date from the server, e.g. "Dec 6, 2026"; nil if it can't be read.
func serverDayText(_ iso: String) -> String? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let date = formatter.date(from: iso) ?? {
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: iso)
    }()
    return date?.formatted(date: .abbreviated, time: .omitted)
}

// MARK: - The editing switch (SRS R11.1d)

private struct CanEditPlanKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False for a viewer in a wedding team, who sees the plan but can't
    /// change it (SRS R11.1d). Screens hide their editing controls then.
    var canEditPlan: Bool {
        get { self[CanEditPlanKey.self] }
        set { self[CanEditPlanKey.self] = newValue }
    }
}
