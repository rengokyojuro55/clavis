import QuickLook
import SwiftUI

/// Una conversazione, come chat o come lettere, con la barra per rispondere.
struct ConversationView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.dismiss) private var dismiss
    @AppStorage("readingMode") private var readingModeRaw = ReadingMode.chat.rawValue
    @State private var messages: [FullMessage] = []
    @State private var isLoading = true
    @State private var isSending = false
    @State private var draft = ""
    @State private var errorText: String?
    @State private var original: FullMessage?
    @State private var compose: ComposeDraft?
    @State private var previewURL: URL?
    @State private var isWorking = false
    @State private var isAsking = false
    @State private var isWriting = false
    @AppStorage(Gemini.enabledKey) private var hasGemini = false

    let thread: MailThread
    let list: MailListModel

    private var account: Account { list.account }

    private var isChat: Bool {
        (ReadingMode(rawValue: readingModeRaw) ?? .chat) == .chat
    }

    /// Le email impaginate, con tabelle o immagini, si vedono nella grafica originale.
    /// Quelle scritte a mano restano fumetti.
    private var single: FullMessage? {
        guard messages.count == 1, let only = messages.first, only.body.html != nil else { return nil }
        let html = only.body.html ?? ""
        let isDesigned = ["<img", "<table"].contains { html.range(of: $0, options: .caseInsensitive) != nil }
        return only.header.isBulk || isDesigned || !isChat ? only : nil
    }

    private var isShowingError: Binding<Bool> {
        Binding(
            get: { errorText != nil },
            set: { if !$0 { errorText = nil } }
        )
    }

    var body: some View {
        content
            .safeAreaInset(edge: .bottom) { replyBar }
            .navigationTitle(thread.counterpart(me: account.email))
            .toolbar(.hidden, for: .tabBar)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { menu }
            }
            .sheet(item: $original) { message in
                OriginalView(message: message)
            }
            .sheet(item: $compose) { draft in
                ComposeView(account: account, draft: draft)
            }
            .quickLookPreview($previewURL)
            .onChange(of: previewURL) { old, _ in
                if let old = old { AttachmentFile.remove(old) }
            }
            .sheet(isPresented: $isAsking) {
                GeminiChatView(
                    title: "Chiedi a Gemini",
                    context: Gemini.describe(messages),
                    suggestions: ["Riassumi la conversazione", "Che cosa devo fare?", "Ci sono date o scadenze?"]
                )
            }
            .overlay {
                if isWorking {
                    ProgressView("Scarico…")
                        .padding(20)
                        .glassy(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .alert("Qualcosa non va", isPresented: isShowingError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(errorText ?? "")
            }
            .task {
                Organizer.shared.opened(thread.id)
                if messages.isEmpty { await load() }
                if session.labels.isEmpty { await session.loadOverview() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if messages.isEmpty {
            VStack(spacing: 12) {
                Spacer()
                if isLoading {
                    ProgressView()
                } else {
                    Text("Messaggio non caricato").foregroundStyle(Color.secondary)
                    Button("Riprova") { Task { await load() } }
                }
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if let message = single {
            SingleMessageView(
                message: message,
                load: { item in try await data(of: item, in: message) },
                open: { item in Task { await open(item, of: message) } }
            )
        } else {
            transcript
        }
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 22) {
                    Text(thread.subject)
                        .font(.system(.title2, design: .rounded, weight: .bold))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ForEach(Array(messages.enumerated()), id: \.element.id) { item in
                        let message = item.element
                        MessageRow(
                            message: message,
                            isMine: message.header.from.email.lowercased() == account.email,
                            isChat: isChat,
                            showOriginal: { original = message },
                            load: { item in try await data(of: item, in: message) },
                            open: { item in Task { await open(item, of: message) } }
                        )
                        .rising(delay: Double(min(item.offset, 6)) * 0.05)
                        .id(message.id)
                    }
                }
                .padding(16)
            }
            .background { AuraBackground().ignoresSafeArea() }
            .onAppear { scroll(proxy) }
            .onChange(of: messages.count) { _, _ in scroll(proxy) }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        // Con un solo messaggio si parte dall'alto, così si vede anche l'oggetto.
        if messages.count > 1, let last = messages.last {
            proxy.scrollTo(last.id, anchor: .top)
        }
    }

    private var menu: some View {
        Menu {
            Section {
                Button {
                    replyAll()
                } label: {
                    Label("Rispondi a tutti", systemImage: "arrowshape.turn.up.left.2")
                }
                Button {
                    Task { await forward() }
                } label: {
                    Label("Inoltra", systemImage: "arrowshape.turn.up.right")
                }
                if let link = messages.last(where: { $0.header.unsubscribe != nil })?.header.unsubscribe {
                    Button {
                        LinkOpener.open(link)
                    } label: {
                        Label("Annulla iscrizione", systemImage: "bell.slash")
                    }
                }
            }
            .disabled(messages.isEmpty)
            if !session.labels.isEmpty {
                Menu {
                    ForEach(session.labels) { label in
                        Button(label.title) {
                            Task { await list.file(thread, in: label) }
                        }
                    }
                } label: {
                    Label(
                        account.isGmail ? "Aggiungi etichetta" : "Sposta in cartella",
                        systemImage: account.isGmail ? "tag" : "folder"
                    )
                }
            }
            Picker("Vista", selection: $readingModeRaw) {
                ForEach(ReadingMode.allCases) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            Button {
                act { await list.setRead([thread], false) }
            } label: {
                Label("Segna come non letto", systemImage: "envelope.badge")
            }
            if list.folder == .inbox {
                Button {
                    act { await list.move([thread], to: .all) }
                } label: {
                    Label("Archivia", systemImage: "archivebox")
                }
            }
            if list.folder == .trash || list.folder == .spam {
                Button {
                    act { await list.move([thread], to: .inbox) }
                } label: {
                    Label("Sposta in arrivo", systemImage: "tray.and.arrow.down")
                }
            } else {
                Button(role: .destructive) {
                    act { await list.move([thread], to: .trash) }
                } label: {
                    Label("Sposta nel cestino", systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
    }

    private func act(_ work: @escaping () async -> Void) {
        dismiss()
        Task { await work() }
    }

    private var replyBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if hasGemini {
                geminiMenu
            }
            TextField("Rispondi…", text: $draft, axis: .vertical)
                .lineLimit(1...5)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .glassy(in: RoundedRectangle(cornerRadius: 22, style: .continuous), isInteractive: true)
            Button {
                Task { await reply() }
            } label: {
                if isSending {
                    ProgressView().frame(width: 32, height: 32)
                } else {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .symbolEffect(.bounce, value: draft.isEmpty)
                }
            }
            .accessibilityLabel("Invia risposta")
            .disabled(isSending || messages.isEmpty || draft.trimmed.isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var geminiMenu: some View {
        Menu {
            Button {
                isAsking = true
            } label: {
                Label("Chiedi sulla conversazione", systemImage: "bubble.left.and.text.bubble.right")
            }
            Section("Prepara una risposta") {
                Button("Rispondi") { suggest("Rispondi in modo utile e naturale.") }
                Button("Accetta") { suggest("Accetta o conferma, con cordialità.") }
                Button("Rifiuta con gentilezza") { suggest("Rifiuta con gentilezza, senza inventare un motivo.") }
                Button("Chiedi più informazioni") { suggest("Chiedi le informazioni che mancano.") }
            }
            if !draft.trimmed.isEmpty {
                Button("Migliora quello che ho scritto") {
                    suggest("Migliora questa bozza senza cambiarne il senso:\n" + draft)
                }
            }
        } label: {
            if isWriting {
                ProgressView().frame(width: 32, height: 32)
            } else {
                Image(systemName: "sparkles")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .glassy(in: Circle(), isInteractive: true)
            }
        }
        .accessibilityLabel("Gemini")
        .disabled(isWriting || messages.isEmpty)
    }

    /// Mette la proposta nella barra: parte solo se la invii tu.
    private func suggest(_ request: String) {
        isWriting = true
        Task {
            defer { isWriting = false }
            do {
                draft = try await Gemini.ask(
                    "CONVERSAZIONE:\n" + Gemini.describe(messages) + "\n\nRICHIESTA:\n" + request,
                    instructions: "Scrivi la risposta email per conto di \(account.email), "
                        + "nella lingua della conversazione, breve e cordiale. "
                        + "Restituisci solo il testo del messaggio, senza oggetto. " + Gemini.safety
                )
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        if messages.isEmpty {
            messages = await MailCache.conversation(id: thread.id, account: account.email)
        }
        do {
            let saved = messages
            // Un messaggio già completo sul telefono non si riscarica.
            let loaded = try await account.reader.conversation(thread, from: list.folder).map { item in
                var copy = item
                if item.isPartial, let old = saved.first(where: { $0.id == item.id && !$0.isPartial }) {
                    copy.body = old.body
                    copy.isPartial = false
                }
                return copy
            }
            if !loaded.isEmpty { messages = loaded }
            isLoading = false
            let unread = loaded.map { $0.header }.filter { !$0.isRead }
            if !unread.isEmpty {
                try await account.client.markConversationRead(unread)
                list.showAsRead(thread.id)
            }
            for item in loaded where item.isPartial {
                let whole = try await account.reader.complete(item)
                if let index = messages.firstIndex(where: { $0.id == item.id }) {
                    messages[index] = whole
                }
            }
            if !loaded.isEmpty { await MailCache.saveConversation(messages, id: thread.id, account: account.email) }
        } catch {
            // Senza rete la copia salvata basta: niente avviso.
            if case MailError.network = error, !messages.isEmpty { return }
            errorText = error.localizedDescription
        }
    }

    private func data(of item: MailAttachment, in message: FullMessage) async throws -> Data {
        let id = message.header.id + "#\(item.id)"
        if let saved = await MailCache.attachment(id: id, account: account.email) { return saved }
        let data = try await account.reader.attachment(item.id, of: message.header)
        await MailCache.saveAttachment(data, id: id, account: account.email)
        return data
    }

    private func open(_ item: MailAttachment, of message: FullMessage) async {
        if isWorking { return }
        isWorking = true
        defer { isWorking = false }
        do {
            previewURL = try AttachmentFile.save(try await data(of: item, in: message), name: item.name)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func replyAll() {
        guard let last = messages.last else { return }
        let header = last.header
        let isMine = header.from.email.lowercased() == account.email
        let main = isMine ? header.to.map { $0.email } : [(header.replyTo ?? header.from).email]
        var seen = Set(main.map { $0.lowercased() } + [account.email])
        var others: [String] = []
        for address in (isMine ? [] : header.to) + header.cc {
            if seen.insert(address.email.lowercased()).inserted { others.append(address.email) }
        }
        compose = ComposeDraft(
            to: main.joined(separator: ", "),
            cc: others.joined(separator: ", "),
            subject: replySubject(header.subject),
            inReplyTo: header.messageID,
            references: header.references
        )
    }

    private func forward() async {
        guard let last = messages.last, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        var files: [OutgoingFile] = []
        do {
            for item in last.body.attachments {
                files.append(OutgoingFile(name: item.name, data: try await data(of: item, in: last)))
            }
        } catch {
            errorText = error.localizedDescription
            return
        }
        let header = last.header
        let intro = "\n\n---------- Messaggio inoltrato ----------\n"
            + "Da: \(header.from.display) <\(header.from.email)>\n"
            + "Data: \(header.date.formatted(date: .long, time: .shortened))\n"
            + "Oggetto: \(header.subject)\n\n"
        compose = ComposeDraft(
            subject: "I: " + header.subject,
            text: intro + last.body.text,
            files: files
        )
    }

    private func replySubject(_ subject: String) -> String {
        let lower = subject.lowercased()
        return lower.hasPrefix("re:") || lower.hasPrefix("r:") ? subject : "Re: " + subject
    }

    private func reply() async {
        let text = draft.trimmed
        guard let last = messages.last, !text.isEmpty else { return }
        let target: [String]
        if let other = messages.last(where: { $0.header.from.email.lowercased() != account.email }) {
            target = [(other.header.replyTo ?? other.header.from).email]
        } else {
            target = last.header.to.map { $0.email }
        }
        isSending = true
        defer { isSending = false }
        do {
            let recipients = try SMTPClient.recipients(from: target.joined(separator: ","))
            try await account.send(OutgoingMail(
                recipients: recipients,
                subject: replySubject(last.header.subject),
                text: text,
                inReplyTo: last.header.messageID,
                references: last.header.references
            ))
        } catch {
            errorText = error.localizedDescription
            return
        }
        draft = ""
        // Il messaggio è partito: se la copia sul server tarda, si vedrà alla prossima apertura.
        if let fresh = try? await account.reader.conversation(thread, from: list.folder), !fresh.isEmpty {
            withAnimation(.spring(duration: 0.4, bounce: 0.2)) { messages = fresh }
        }
    }
}

struct MessageHeading: View {
    let message: FullMessage

    var body: some View {
        HStack(spacing: 10) {
            AvatarView(name: message.header.from.display, size: 34)
            VStack(alignment: .leading, spacing: 1) {
                Text(message.header.from.display)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(message.header.from.email)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
                    .lineLimit(1)
                Text(message.header.date.fullLabel)
                    .font(.caption)
                    .foregroundStyle(Color.secondary)
            }
            Spacer()
        }
    }
}

struct MessageRow: View {
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @State private var isExpanded = false
    @State private var translation: String?

    let message: FullMessage
    let isMine: Bool
    let isChat: Bool
    let showOriginal: () -> Void
    let load: (MailAttachment) async throws -> Data
    let open: (MailAttachment) -> Void

    private var short: String { MIMEParser.withoutQuote(message.body.text) }
    private var shown: String {
        let text = translation ?? (isExpanded ? message.body.text : short)
        return text.isEmpty ? "(messaggio senza testo)" : text
    }

    /// I messaggi lunghi o con altro sotto occupano tutta la larghezza, così i bordi sono allineati.
    private var isWide: Bool {
        !isMine && (shown.count > 140 || message.body.html != nil || !message.body.attachments.isEmpty)
    }

    var body: some View {
        if isChat {
            VStack(alignment: isMine ? .trailing : .leading, spacing: 8) {
                if !isMine { MessageHeading(message: message) }
                Text(LinkFinder.attributed(shown))
                    .textSelection(.enabled)
                    .tint(isMine ? Color.white : Theme.named(themeRaw).color)
                    .environment(\.openURL, LinkOpener.action)
                    .lineSpacing(3)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 13)
                    .frame(maxWidth: isWide ? .infinity : nil, alignment: .leading)
                    .foregroundStyle(isMine ? Color.white : Color.primary)
                    .background(
                        isMine
                            ? AnyShapeStyle(Theme.named(themeRaw).gradient)
                            : AnyShapeStyle(Color(.secondarySystemGroupedBackground)),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                extras
                if isMine {
                    Text(message.header.date.fullLabel)
                        .font(.caption)
                        .foregroundStyle(Color.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: isMine ? .trailing : .leading)
            .padding(.leading, isMine ? 40 : 0)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                MessageHeading(message: message)
                Text(LinkFinder.attributed(shown))
                    .textSelection(.enabled)
                    .environment(\.openURL, LinkOpener.action)
                extras
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
            )
        }
    }

    @ViewBuilder
    private var extras: some View {
        if !message.body.attachments.isEmpty {
            AttachmentList(attachments: message.body.attachments, load: load, open: open)
        }
        if isMine {
            HStack(spacing: 8) { textButtons }.buttonStyle(ChipStyle())
        } else {
            LinkList(message: message)
            SmartTools(text: short, isPartial: message.isPartial, translation: $translation) { textButtons }
        }
    }

    @ViewBuilder
    private var textButtons: some View {
        if translation == nil, short != message.body.text {
            Button {
                withAnimation(.smooth) { isExpanded.toggle() }
            } label: {
                Label(
                    isExpanded ? "Mostra meno" : "Mostra tutto",
                    systemImage: isExpanded ? "chevron.up" : "chevron.down"
                )
            }
        }
        if message.body.html != nil {
            Button(action: showOriginal) {
                Label("Originale", systemImage: "doc.richtext")
            }
        }
    }
}

/// L'email con la sua grafica, in un foglio.
struct OriginalView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var translation: String?
    let message: FullMessage

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                SmartTools(text: message.body.text, html: message.body.html, isPartial: message.isPartial, translation: $translation) { }
                    .padding(12)
                HTMLMessageView(html: translation ?? message.body.html ?? "")
            }
                .navigationTitle(message.header.from.display)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Fine") { dismiss() }
                    }
                }
        }
    }
}
