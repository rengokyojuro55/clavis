import SwiftUI

enum SettingsPage: String, CaseIterable, Identifiable {
    case accounts, look, reading, writing, alerts, gemini, privacy

    var id: String { rawValue }

    var title: String {
        switch self {
        case .accounts: return "Account"
        case .look: return "Aspetto"
        case .reading: return "Lettura"
        case .writing: return "Scrittura"
        case .alerts: return "Avvisi"
        case .gemini: return "Gemini"
        case .privacy: return "Privacy"
        }
    }

    var symbol: String {
        switch self {
        case .accounts: return "person.crop.circle.fill"
        case .look: return "paintpalette.fill"
        case .reading: return "book.fill"
        case .writing: return "signature"
        case .alerts: return "bell.fill"
        case .gemini: return "sparkles"
        case .privacy: return "hand.raised.fill"
        }
    }

    var color: Color {
        switch self {
        case .accounts: return .blue
        case .look: return .pink
        case .reading: return .orange
        case .writing: return .teal
        case .alerts: return .red
        case .gemini: return .purple
        case .privacy: return .green
        }
    }
}

/// Le impostazioni come schede di vetro: ognuna si allarga e diventa la sua pagina.
struct SettingsView: View {
    @EnvironmentObject private var session: Session
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @AppStorage("readingMode") private var readingModeRaw = ReadingMode.chat.rawValue
    @AppStorage("signature") private var signature = ""
    @AppStorage(Notifier.enabledKey) private var notifies = false
    @AppStorage(Gemini.enabledKey) private var hasGemini = false
    @Namespace private var zoom

    let account: Account

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                GlassGroup(spacing: 8) {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(Array(SettingsPage.allCases.enumerated()), id: \.element) { item in
                            NavigationLink(value: item.element) { card(item.element) }
                                .buttonStyle(PressStyle())
                                .matchedTransitionSource(id: item.element, in: zoom)
                                .rising(delay: Double(item.offset) * 0.04)
                        }
                    }
                    .padding(16)
                }
            }
            .background { AuraBackground().ignoresSafeArea() }
            .navigationTitle("Impostazioni")
            .navigationDestination(for: SettingsPage.self) { page in
                SettingsPageView(page: page, account: account)
                    .navigationTransition(.zoom(sourceID: page, in: zoom))
            }
        }
    }

    private func card(_ page: SettingsPage) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: page.symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.white)
                .frame(width: 44, height: 44)
                .background(page.color.gradient, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(page.title).font(.system(.headline, design: .rounded))
                Text(detail(page))
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(Color.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .contentShape(Rectangle())
        .glassy(in: RoundedRectangle(cornerRadius: 26, style: .continuous), isInteractive: true)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ page: SettingsPage) -> String {
        switch page {
        case .accounts: return session.accounts.count == 1 ? account.email : "\(session.accounts.count) account"
        case .look: return Theme.named(themeRaw).title
        case .reading: return (ReadingMode(rawValue: readingModeRaw) ?? .chat).title
        case .writing: return signature.trimmed.isEmpty ? "Nessuna firma" : "Firma attiva"
        case .alerts: return notifies ? "Attivi" : "Spenti"
        case .gemini: return hasGemini ? "Collegato" : "Da collegare"
        case .privacy: return "I tuoi dati"
        }
    }
}

struct SettingsPageView: View {
    @EnvironmentObject private var session: Session
    @AppStorage("readingMode") private var readingModeRaw = ReadingMode.chat.rawValue
    @AppStorage(RemoteImages.key) private var loadImages = false
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @AppStorage("appearance") private var appearanceRaw = Appearance.system.rawValue
    @AppStorage("showPreviews") private var showPreviews = true
    @AppStorage(AutoTranslation.key) private var autoTranslate = false
    @AppStorage(SmartInbox.enabledKey) private var isSmart = true
    @AppStorage("signature") private var signature = ""
    @AppStorage(Notifier.enabledKey) private var notifies = false
    @AppStorage(Notifier.lastCheckKey) private var lastCheck = 0.0
    @AppStorage(Notifier.failuresKey) private var failures = 0
    @Environment(\.scenePhase) private var scenePhase
    @State private var canRefresh = true
    @State private var isDenied = false
    @State private var isAdding = false
    @State private var removing: Account?

    let page: SettingsPage
    let account: Account

    private var isRemoving: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    var body: some View {
        Form { sections }
            .auraBackground()
            .animation(.smooth, value: notifies)
            .navigationTitle(page.title)
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: notifies) { _, on in
                guard on else { return }
                Task {
                    if await !Notifier.requestPermission() {
                        notifies = false
                        isDenied = true
                    }
                }
            }
            .alert("Avvisi bloccati", isPresented: $isDenied) {
                Button("Apri Impostazioni") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                Button("Non ora", role: .cancel) { }
            } message: {
                Text("Consenti le notifiche di Clavis nelle Impostazioni dell'iPhone, poi riattiva gli avvisi.")
            }
            .sheet(isPresented: $isAdding) {
                SignInView(isAdding: true)
            }
            .confirmationDialog(
                "Togliere questo account da Clavis?", isPresented: isRemoving, titleVisibility: .visible,
                presenting: removing
            ) { item in
                Button("Togli \(item.email)", role: .destructive) {
                    session.remove(item)
                }
            } message: { item in
                Text(removalNote(item))
            }
    }

    private func removalNote(_ item: Account) -> String {
        let note = "Le email restano sul server del tuo servizio di posta."
        switch Outbox.shared.count(of: item.email) {
        case 0: return note
        case 1: return note + " C'è un'email non ancora spedita: verrà eliminata."
        case let count: return note + " Ci sono \(count) email non ancora spedite: verranno eliminate."
        }
    }

    @ViewBuilder
    private var sections: some View {
        switch page {
        case .accounts: accountSections
        case .look: lookSections
        case .reading: readingSections
        case .writing:
            Section {
                TextField("Firma", text: $signature, axis: .vertical).lineLimit(2...8)
            } footer: {
                Text("Si aggiunge da sola ai nuovi messaggi.")
            }
        case .alerts: alertSections
        case .gemini: GeminiSettingsSection()
        case .privacy: PrivacySections()
        }
    }

    @ViewBuilder
    private var accountSections: some View {
        Section {
            ForEach(session.accounts) { item in
                Button {
                    session.activate(item)
                } label: {
                    HStack(spacing: 12) {
                        AvatarView(name: item.email, size: 38)
                        Text(item.email).foregroundStyle(Color.primary).lineLimit(1)
                        Spacer()
                        if item === account { Image(systemName: "checkmark") }
                    }
                }
                .swipeActions {
                    Button("Togli", role: .destructive) { removing = item }
                }
            }
            Button {
                isAdding = true
            } label: {
                Label("Aggiungi account", systemImage: "plus")
            }
        }
        Section {
            Button("Togli l'account in uso", role: .destructive) { removing = account }
        }
    }

    @ViewBuilder
    private var lookSections: some View {
        Section("Colore") { ThemePicker(selection: $themeRaw) }
        Section {
            Picker("Tema", selection: $appearanceRaw) {
                ForEach(Appearance.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        Section { Toggle("Anteprima del testo nell'elenco", isOn: $showPreviews) }
    }

    @ViewBuilder
    private var readingSections: some View {
        Section {
            Toggle("Posta intelligente", isOn: $isSmart)
        } footer: {
            Text("Raggruppa le email da leggere: prima le persone, poi notifiche e newsletter.")
        }
        Section("Conversazioni come") {
            Picker("Conversazioni come", selection: $readingModeRaw) {
                ForEach(ReadingMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .pickerStyle(.segmented)
        }
        Section {
            Toggle("Traduci automaticamente", isOn: $autoTranslate)
        } footer: {
            Text("Se è spento, tocca Traduci dentro l'email quando ti serve.")
        }
        Section {
            Toggle("Carica sempre le immagini", isOn: $loadImages)
        } footer: {
            Text("Se è spento, tocca Carica le immagini dentro l'email. Le immagini scaricate da Internet possono dire al mittente che hai aperto il messaggio.")
        }
    }

    @ViewBuilder
    private var alertSections: some View {
        Section {
            Toggle("Avvisi per le nuove email", isOn: $notifies)
            if notifies {
                Button("Manda un avviso di prova") {
                    Task { await Notifier.test() }
                }
                if !canRefresh {
                    Button("Accendi l'aggiornamento in background") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
                LabeledContent("Ultimo controllo in background") {
                    Text(lastCheck == 0
                        ? "Mai"
                        : Date(timeIntervalSince1970: lastCheck).formatted(date: .abbreviated, time: .shortened))
                }
                if lastCheck > 0, failures > 0 {
                    Text(failures == 1 ? "Un account non ha risposto." : "\(failures) account non hanno risposto.")
                        .font(.footnote)
                        .foregroundStyle(Color.red)
                }
            }
        } footer: {
            Text("Con l'app aperta controlla ogni 45 secondi. In background decide iOS: possono passare ore. Se chiudi l'app dal selettore delle app, iOS smette di controllare finché non la riapri.")
        }
        .onChange(of: scenePhase, initial: true) { _, _ in
            canRefresh = UIApplication.shared.backgroundRefreshStatus == .available
        }
        if notifies {
            Section {
                Text("1. In Comandi Rapidi apri Automazione e tocca +.")
                Text("2. Scegli App, seleziona quelle che apri spesso, poi Viene aperta ed Esegui immediatamente.")
                Text("3. Tocca Avanti, cerca Clavis e scegli Controlla la posta.")
                Link("Apri Comandi Rapidi", destination: URL(string: "shortcuts://")!)
            } header: {
                Text("Avvisi più frequenti")
            } footer: {
                Text("Ogni volta che apri una di quelle app, Clavis controlla la posta senza aprirsi, al massimo ogni 3 minuti. Puoi aggiungere altre automazioni, per esempio a un'ora precisa.")
            }
        }
    }
}
