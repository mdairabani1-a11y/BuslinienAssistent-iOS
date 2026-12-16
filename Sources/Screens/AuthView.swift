import SwiftUI

struct AuthView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.colorScheme) private var scheme

    @State private var isRegisterMode = false
    @State private var displayName = ""
    @State private var email = ""
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorMessage: String? = nil
    @State private var infoMessage: String? = nil

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // ÖPNV Hero Branding
                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        HaltestelleBadge(size: 42)
                        TransitLineBadge(lineNumber: "ÖPNV", accentColor: TransitColor.blue)
                    }
                    Text("Buslinien Assistent")
                        .font(.system(size: 28, weight: .black, design: .rounded))
                    Text("Professionelle 3D-Busnavigation & Dienstplan")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 36)

                Picker("Modus", selection: $isRegisterMode) {
                    Text("Anmelden").tag(false)
                    Text("Registrieren").tag(true)
                }
                .pickerStyle(.segmented)

                TransitCard(accentColor: TransitColor.blue) {
                    if isRegisterMode {
                        TextField("Fahrername", text: $displayName)
                            .textFieldStyle(.roundedBorder)
                            .textContentType(.name)
                    }

                    TextField("E-Mail-Adresse", text: $email)
                        .textFieldStyle(.roundedBorder)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.emailAddress)

                    SecureField("Passwort", text: $password)
                        .textFieldStyle(.roundedBorder)
                        .textContentType(isRegisterMode ? .newPassword : .password)

                    if let err = errorMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(TransitColor.red)
                            Text(err)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TransitColor.red)
                        }
                    }

                    if let info = infoMessage {
                        HStack(spacing: 8) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(TransitColor.emerald)
                            Text(info)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(TransitColor.emerald)
                        }
                    }

                    Button {
                        Task { await submit() }
                    } label: {
                        HStack {
                            if isLoading { ProgressView().tint(.white) }
                            Text(isRegisterMode ? "Konto erstellen" : "Anmelden")
                                .font(.headline.bold())
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(TransitColor.blue)
                    .disabled(isLoading || email.trimmingCharacters(in: .whitespaces).isEmpty || password.count < 6)

                    if !isRegisterMode {
                        Button("Passwort vergessen?") {
                            Task { await resetPassword() }
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(TransitColor.blue)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            .padding(20)
        }
        .background((scheme == .dark ? TransitColor.navy : TransitColor.bgLight).ignoresSafeArea())
    }

    private func submit() async {
        isLoading = true
        errorMessage = nil
        infoMessage = nil
        do {
            let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
            if isRegisterMode {
                try await FirebaseRestClient.shared.signUp(name: displayName.trimmingCharacters(in: .whitespaces), email: cleanEmail, password: password)
            } else {
                try await FirebaseRestClient.shared.signIn(email: cleanEmail, password: password)
            }
            await appState.onAuthSuccess()
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func resetPassword() async {
        let cleanEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty else {
            errorMessage = "Bitte gib zuerst deine E-Mail-Adresse ein."
            return
        }
        isLoading = true
        errorMessage = nil
        do {
            try await FirebaseRestClient.shared.sendPasswordReset(email: cleanEmail)
            infoMessage = "Link zum Zurücksetzen wurde an \(cleanEmail) gesendet."
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }
}
