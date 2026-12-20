//
//  SharingScreen.swift
//  Project iRockgel
//

import SwiftUI
import UIKit

/// Sharing (SRS R11), opened from the Profile tab (SRS R2.7).
///
/// For now this chooses the Rockgel server sharing will use (SRS R11.11a,
/// R11.11b): the Rockgel server, or the user's own running the open-source
/// server code. An address is checked before it is saved: it must use
/// HTTPS and answer as a Rockgel server with an API this app speaks. The
/// app contacts a server only when the user checks one here (R11.11f).
/// Wedding teams themselves (joining, online sync and the team cloud) come
/// in a later update.
struct SharingScreen: View {
    @AppStorage(TeamKeys.server) private var savedServer = ""
    private let accounts = AccountManager.shared

    @State private var usesOwnServer = false
    @State private var typedAddress = ""
    @State private var isChecking = false
    @State private var problem: String?
    @State private var confirmation: String?

    private var currentServer: String {
        RockgelServer.normalize(savedServer) ?? RockgelServer.defaultAddress
    }

    var body: some View {
        Form {
            Section {
                Text("Soon you'll be able to bring your partner, Day-of Coordinator, family and vendors into your wedding team, and keep everyone's plan up to date through a Rockgel server, encrypted so only your team can read it.")
                Text("Until then, you can share your plans with a backup file from Backup & Restore.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if let account = accounts.account {
                    // An account stays on its server (SRS R12.1b).
                    LabeledContent("Using", value: RockgelServer.host(of: account.server))
                    Text("You're signed in to an account on this server, and an account stays on the server it was created on. Sign out on the Account screen to choose another.")
                        .foregroundStyle(.secondary)
                } else {
                    Picker("Server", selection: $usesOwnServer) {
                        Text("Rockgel Server").tag(false)
                        Text("My Own Server").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: usesOwnServer) { _, ownServer in
                        problem = nil
                        if !ownServer {
                            RockgelServer.save(RockgelServer.defaultAddress)
                            savedServer = ""
                        }
                    }

                    if usesOwnServer {
                        TextField("https://rockgel.example.com", text: $typedAddress)
                            .keyboardType(.URL)
                            .textContentType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.done)
                            .onSubmit(check)

                        Button(action: check) {
                            HStack {
                                Text("Check and Save")
                                if isChecking {
                                    Spacer()
                                    ProgressView()
                                }
                            }
                        }
                        .disabled(isChecking || typedAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if let problem {
                        Text(problem)
                            .foregroundStyle(.red)
                    }

                    LabeledContent("Using", value: RockgelServer.host(of: currentServer))
                }
            } header: {
                Text("Server")
            } footer: {
                Text("A wedding team uses one server, chosen by the partner who starts it, and invites carry its address. Anyone can run their own copy of the open-source Rockgel server. With your own server chosen, \(AppInfo.name) never contacts the Rockgel server.")
            }
        }
        .navigationTitle("Sharing")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            usesOwnServer = currentServer != RockgelServer.defaultAddress
            if usesOwnServer { typedAddress = currentServer }
        }
        .alert(
            confirmation ?? "",
            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })
        ) {
            Button("OK", role: .cancel) {}
        }
    }

    /// Checks the typed address and saves it if it's a compatible Rockgel
    /// server over HTTPS (SRS R11.11b).
    private func check() {
        guard !isChecking else { return }
        problem = nil
        isChecking = true
        let typed = typedAddress
        Task {
            defer { isChecking = false }
            do {
                let (address, _) = try await RockgelServer.check(typed: typed)
                RockgelServer.save(address)
                savedServer = address == RockgelServer.defaultAddress ? "" : address
                typedAddress = address
                confirmation = "Sharing will use \(RockgelServer.host(of: address))."
            } catch let checkProblem as RockgelServer.CheckProblem {
                problem = checkProblem.message
            } catch {
                problem = RockgelServer.CheckProblem.unreachable.message
            }
        }
    }
}

#Preview {
    NavigationStack {
        SharingScreen()
    }
}
