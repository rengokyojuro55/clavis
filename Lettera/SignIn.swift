import SwiftUI

/// La scelta del servizio: al primo avvio, o per aggiungere un account.
struct SignInView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue

    var isAdding = false

    var body: some View {
        NavigationStack {
            Form {
                if !isAdding {
                    VStack(spacing: 12) {
                        Image(systemName: "envelope.open.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(Color.white)
                            .frame(width: 96, height: 96)
                            .background(
                                Theme.named(themeRaw).gradient,
                                in: RoundedRectangle(cornerRadius: 26, style: .continuous)
                            )
                        Text("La tua posta, più bella.")
                            .font(.system(.title2, design: .rounded, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                }
                Section("Scegli il tuo servizio") {
                    ForEach(MailProvider.allCases) { provider in
                        NavigationLink(value: provider) {
                            HStack(spacing: 12) {
                                AvatarView(name: provider.title, size: 34)
                                Text(provider.title)
                            }
                        }
                    }
                }
                Section {
                    NavigationLink("Privacy") { PrivacyView() }
                } footer: {
                    Text("Clavis non ha un suo server: parla direttamente con il tuo servizio di posta.")
                }
            }
            .auraBackground()
            .navigationTitle(isAdding ? "Aggiungi account" : "Clavis")
            .navigationDestination(for: MailProvider.self) { provider in
                if provider == .outlook {
                    OutlookInfoView()
                } else {
                    SignInForm(provider: provider) {
                        if isAdding { dismiss() }
                    }
                }
            }
            .toolbar {
                if isAdding {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Annulla") { dismiss() }
                    }
                }
            }
        }
    }
}

struct SignInForm: View {
    @EnvironmentObject private var session: Session
    @State private var email = ""
    @State private var password = ""
    @State private var imapHost = ""
    @State private var smtpHost = ""
    @State private var smtpPort: UInt16 = 465
    @State private var isWorking = false
    @State private var errorText: String?

    let provider: MailProvider
    let done: () -> Void

    private var server: MailServer? {
        if let known = provider.server { return known }
        if imapHost.trimmed.isEmpty || smtpHost.trimmed.isEmpty { return nil }
        return MailServer(
            imapHost: imapHost.trimmed.lowercased(), smtpHost: smtpHost.trimmed.lowercased(), smtpPort: smtpPort
        )
    }

    var body: some View {
        Form {
            Section {
                TextField(provider.example, text: $email)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(provider.usesAppPassword ? "Password per le app" : "Password", text: $password)
            } footer: {
                Text("La password resta nel Portachiavi di questo iPhone e viene mandata solo al tuo servizio di posta.")
            }
            if provider == .other {
                Section("Server") {
                    hostField("IMAP, es. imap.tuodominio.it", text: $imapHost)
                    hostField("SMTP, es. smtp.tuodominio.it", text: $smtpHost)
                    Picker("Porta SMTP", selection: $smtpPort) {
                        Text("465 (SSL)").tag(UInt16(465))
                        Text("587 (STARTTLS)").tag(UInt16(587))
                    }
                }
            }
            if let errorText = errorText {
                Section {
                    Text(errorText).foregroundStyle(Color.red)
                }
            }
            Section {
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Text("Accedi")
                        Spacer()
                        if isWorking { ProgressView() }
                    }
                }
                .disabled(isWorking || server == nil || email.trimmed.isEmpty || password.trimmed.isEmpty)
            }
            Section("Come fare") {
                ForEach(Array(provider.steps.enumerated()), id: \.offset) { step in
                    Text("\(step.offset + 1). \(step.element)")
                }
                if let link = provider.link {
                    Link("Apri la pagina", destination: link)
                }
            }
        }
        .auraBackground()
        .navigationTitle(provider.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func hostField(_ title: String, text: Binding<String>) -> some View {
        TextField(title, text: text)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    private func signIn() async {
        guard let server = server else { return }
        isWorking = true
        errorText = nil
        defer { isWorking = false }
        let clean = provider.usesAppPassword
            ? password.components(separatedBy: .whitespacesAndNewlines).joined()
            : password.trimmingCharacters(in: .newlines)
        do {
            try await session.add(email: email, password: clean, server: server)
            done()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

struct OutlookInfoView: View {
    var body: some View {
        Form {
            Section {
                Text("Microsoft non accetta più la password, nemmeno quella per le app, da programmi di posta esterni. Serve un accesso speciale che Clavis non ha ancora.")
            }
            Section("Che cosa puoi fare") {
                Text("Da Outlook sul web attiva l'inoltro verso una casella che usi in Clavis: vedrai qui le email che arrivano. Le risposte partiranno da quella casella.")
                Link("Apri Outlook", destination: URL(string: "https://outlook.live.com/mail")!)
            }
        }
        .auraBackground()
        .navigationTitle("Outlook e Hotmail")
        .navigationBarTitleDisplayMode(.inline)
    }
}
