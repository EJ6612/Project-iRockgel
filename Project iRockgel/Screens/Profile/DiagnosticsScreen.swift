//
//  DiagnosticsScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// Lets the user send a troubleshooting email (SRS 8.2.2.1).
///
/// The user can describe the problem and switch off any technical detail
/// they don't want to share (SRS 8.2.1). The button only opens their email
/// app with everything filled in; they can still edit it there, and nothing
/// is sent unless they send it themselves.
struct DiagnosticsScreen: View {
    @Environment(\.openURL) private var openURL

    @State private var diagnosticItems: [DiagnosticItem] = []
    @State private var problemDescription = ""
    /// Keys of the items the user switched off. Everything starts included.
    @State private var excludedKeys: Set<String> = []
    @State private var isShowingNoEmailAppAlert = false

    private var emailSubject: String {
        "\(AppInfo.name) diagnostics"
    }

    private var emailBody: String {
        DeviceDiagnostics.emailBody(
            problemDescription: problemDescription,
            includedItems: diagnosticItems.filter { !excludedKeys.contains($0.key) }
        )
    }

    var body: some View {
        Form {
            Section {
                Text("Having trouble? This opens an email to the developer with details that help with troubleshooting. Your wedding information (names, dates, vendors, events and checklists) is never included.")
            }

            Section("What went wrong? (optional)") {
                TextField("Describe the problem", text: $problemDescription, axis: .vertical)
                    .lineLimit(4...)
            }

            // One switch per detail, showing exactly what will be sent.
            Section {
                ForEach(diagnosticItems) { item in
                    Toggle(isOn: binding(for: item)) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.label)
                            Text(item.value)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Information to Include")
            } footer: {
                Text("You can still edit or remove anything in your email app before sending.")
            }

            Section {
                Button {
                    openEmail()
                } label: {
                    Label("Open Email App", systemImage: "envelope")
                }
            }
        }
        .navigationTitle("Send Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // Gathered once; these details don't change while the screen is open.
            if diagnosticItems.isEmpty {
                diagnosticItems = DeviceDiagnostics.collect()
            }
        }
        .alert("No Email App Found", isPresented: $isShowingNoEmailAppAlert) {
            Button("Copy Email Text") {
                UIPasteboard.general.string = emailBody
            }
            Button("OK", role: .cancel) {}
        } message: {
            Text("Copy the email text and send it to \(DeviceDiagnostics.emailAddress) from any email app.")
        }
    }

    /// Whether `item` is included, as a switch's on/off state.
    private func binding(for item: DiagnosticItem) -> Binding<Bool> {
        Binding(
            get: { !excludedKeys.contains(item.key) },
            set: { isIncluded in
                if isIncluded {
                    excludedKeys.remove(item.key)
                } else {
                    excludedKeys.insert(item.key)
                }
            }
        )
    }

    private func openEmail() {
        guard let url = DeviceDiagnostics.emailURL(subject: emailSubject, body: emailBody) else {
            isShowingNoEmailAppAlert = true
            return
        }
        openURL(url) { accepted in
            if !accepted {
                isShowingNoEmailAppAlert = true
            }
        }
    }
}

#Preview {
    NavigationStack {
        DiagnosticsScreen()
    }
}
