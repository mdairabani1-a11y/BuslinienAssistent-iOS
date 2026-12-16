import SwiftUI

struct ProfileView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var currentPw = ""
    @State private var newPw = ""
    @State private var pwMessage: String? = nil
    @State private var showDeleteConfirm = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // Official Fahrerausweis Header
                    TransitCard(accentColor: TransitColor.blue) {
                        HStack(spacing: 14) {
                            HaltestelleBadge(size: 46)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("FAHRERAUSWEIS · ÖPNV")
                                    .font(.caption2.weight(.black))
                                    .foregroundStyle(TransitColor.blue)
                                Text(appState.userProfile?.displayName.isEmpty == false ? appState.userProfile!.displayName : "Busfahrer")
                                    .font(.title3.weight(.black))
                                Text(appState.userProfile?.email ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if appState.userProfile?.isAdmin == true {
                                TransitStatusPill(text: "Admin", color: TransitColor.amber)
                            } else {
                                TransitStatusPill(text: "Aktiv", color: TransitColor.emerald)
                            }
                        }

                        HStack(spacing: 10) {
                            TransitMetricTile(label: "Linien", value: "\(appState.routes.count)", icon: "bus.fill")
                            TransitMetricTile(label: "Dienstpläne", value: "\(appState.dienstplans.count)", icon: "calendar", accentColor: TransitColor.emerald)
                            TransitMetricTile(label: "Favoriten", value: "\(appState.favoriteRouteIds.count)", icon: "star.fill", accentColor: TransitColor.amber)
                        }
                    }

                    // Reports Navigation
                    TransitCard {
                        NavigationLink {
                            ReportsListView(isAdminMode: false)
                        } label: {
                            HStack {
                                Image(systemName: "flag.fill").foregroundStyle(TransitColor.amber)
                                Text("Meine Meldungen").font(.subheadline.bold())
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)

                        if appState.userProfile?.isAdmin == true {
                            Divider()
                            NavigationLink {
                                ReportsListView(isAdminMode: true)
                            } label: {
                                HStack {
                                    Image(systemName: "shield.lefthalf.filled").foregroundStyle(TransitColor.blue)
                                    Text("Admin-Meldungen").font(.subheadline.bold())
                                    Spacer()
                                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // Password Change Card
                    TransitCard {
                        Text("Passwort ändern")
                            .font(.headline.bold())
                        SecureField("Aktuelles Passwort", text: $currentPw)
                            .textFieldStyle(.roundedBorder)
                        SecureField("Neues Passwort (mind. 6 Zeichen)", text: $newPw)
                            .textFieldStyle(.roundedBorder)
                        if let pwMessage {
                            Text(pwMessage).font(.caption.bold()).foregroundStyle(TransitColor.emerald)
                        }
                        Button("Passwort aktualisieren") {
                            Task { await updatePassword() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(TransitColor.blue)
                        .disabled(currentPw.isEmpty || newPw.count < 6)
                    }

                    // Sign Out & Account Actions
                    TransitCard {
                        Button(role: .destructive) {
                            Task { await appState.signOut() }
                        } label: {
                            Label("Abmelden", systemImage: "rectangle.portrait.and.arrow.right")
                                .font(.subheadline.bold())
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)

                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Text("Konto dauerhaft löschen")
                                .font(.caption.bold())
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(16)
            }
            .background((scheme == .dark ? TransitColor.navy : TransitColor.bgLight).ignoresSafeArea())
            .navigationTitle("Profil")
            .alert("Konto wirklich löschen?", isPresented: $showDeleteConfirm) {
                Button("Löschen", role: .destructive) {
                    Task {
                        try? await FirebaseRestClient.shared.deleteAccount()
                        await appState.signOut()
                    }
                }
                Button("Abbrechen", role: .cancel) {}
            }
        }
    }

    private func updatePassword() async {
        do {
            try await FirebaseRestClient.shared.changePassword(currentPassword: currentPw, newPassword: newPw)
            currentPw = ""
            newPw = ""
            pwMessage = "Passwort wurde erfolgreich geändert."
        } catch {
            pwMessage = error.localizedDescription
        }
    }
}

struct ReportsListView: View {
    let isAdminMode: Bool
    @State private var reports: [ProblemReport] = []
    @State private var isLoading = true

    var body: some View {
        List {
            if isLoading {
                ProgressView()
            } else if reports.isEmpty {
                Text("Keine Meldungen vorhanden.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(reports) { report in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(report.type).font(.headline)
                            Spacer()
                            TransitStatusPill(
                                text: report.status,
                                color: statusColor(report.status)
                            )
                        }
                        if !report.routeName.isEmpty {
                            Text(report.routeName)
                                .font(.caption.bold())
                                .foregroundStyle(TransitColor.blue)
                        }
                        Text(report.description)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if !report.adminReply.isEmpty {
                            Text("Antwort: \(report.adminReply)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(TransitColor.emerald)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .navigationTitle(isAdminMode ? "Admin-Meldungen" : "Meine Meldungen")
        .task {
            reports = await RouteRepository.shared.fetchProblemReports(onlyMine: !isAdminMode)
            isLoading = false
        }
    }

    private func statusColor(_ status: String) -> Color {
        switch status.lowercased() {
        case "erledigt": return TransitColor.emerald
        case "in arbeit": return TransitColor.amber
        default: return TransitColor.red
        }
    }
}
