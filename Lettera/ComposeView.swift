import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Con che cosa si apre la finestra di scrittura.
struct ComposeDraft: Identifiable, Codable {
    var id = UUID()
    var to = ""
    var cc = ""
    var subject = ""
    var text = ""
    var inReplyTo = ""
    var references = ""
    var files: [OutgoingFile] = []
    /// Già scritta prima: la firma c'è.
    var isReopened = false
    var notice: String?
}

struct ComposeView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("signature") private var signature = ""
    @State private var draft: ComposeDraft
    @State private var errorText: String?
    @State private var photos: [PhotosPickerItem] = []
    @State private var isPickingFile = false
    @State private var hasPrepared = false
    @State private var request = ""
    @State private var isWriting = false
    @AppStorage(Gemini.enabledKey) private var hasGemini = false

    let account: Account
    /// Gmail accetta 25 MB già codificati, cioè circa 18 MB di file.
    private static let maximumSize = 18_000_000

    init(account: Account, draft: ComposeDraft) {
        self.account = account
        _draft = State(initialValue: draft)
        _errorText = State(initialValue: draft.notice)
    }

    private var cannotSend: Bool {
        draft.to.trimmed.isEmpty || (draft.text.trimmed.isEmpty && draft.files.isEmpty)
    }

    private var isEmpty: Bool {
        draft.to.trimmed.isEmpty && draft.subject.trimmed.isEmpty && draft.files.isEmpty
            && (draft.text.trimmed.isEmpty || draft.text.trimmed == signature.trimmed)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    addressField("A", text: $draft.to)
                    addressField("Cc", text: $draft.cc)
                    TextField("Oggetto", text: $draft.subject)
                }
                if let errorText = errorText {
                    Section {
                        Text(errorText).foregroundStyle(Color.red)
                    }
                }
                Section {
                    TextEditor(text: $draft.text)
                        .frame(minHeight: 220)
                }
                if hasGemini {
                    Section("Scrivi con Gemini") {
                        TextField("Es. chiedi di spostare la riunione a martedì", text: $request, axis: .vertical)
                            .lineLimit(1...4)
                        Button {
                            Task { await write() }
                        } label: {
                            HStack {
                                Label("Scrivi il testo", systemImage: "sparkles")
                                Spacer()
                                if isWriting { ProgressView() }
                            }
                        }
                        .disabled(isWriting || request.trimmed.isEmpty)
                    }
                }
                Section("Allegati") {
                    ForEach(draft.files) { file in
                        HStack {
                            Label(file.name, systemImage: "doc").lineLimit(1)
                            Spacer()
                            Text(Int64(file.data.count).formatted(.byteCount(style: .file)))
                                .font(.caption)
                                .foregroundStyle(Color.secondary)
                        }
                    }
                    .onDelete { draft.files.remove(atOffsets: $0) }
                    PhotosPicker(selection: $photos, matching: .images) {
                        Label("Aggiungi foto", systemImage: "photo")
                    }
                    Button {
                        isPickingFile = true
                    } label: {
                        Label("Aggiungi file", systemImage: "folder")
                    }
                }
            }
            .auraBackground()
            .navigationTitle(draft.subject.isEmpty ? "Nuovo messaggio" : draft.subject)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(!isEmpty)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Invia") { send() }
                        .disabled(cannotSend)
                }
            }
            .fileImporter(
                isPresented: $isPickingFile, allowedContentTypes: [.item], allowsMultipleSelection: true
            ) { result in
                addFiles(result)
            }
            .onChange(of: photos) { _, items in
                if !items.isEmpty { Task { await addPhotos(items) } }
            }
            .onAppear {
                if !hasPrepared, !draft.isReopened, !signature.trimmed.isEmpty {
                    draft.text = "\n\n" + signature + draft.text
                }
                hasPrepared = true
            }
        }
    }

    private func addressField(_ title: String, text: Binding<String>) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.secondary)
            TextField("nome@esempio.it", text: text)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func addFiles(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result else { return }
        for url in urls {
            let hasAccess = url.startAccessingSecurityScopedResource()
            defer { if hasAccess { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                add(OutgoingFile(name: url.lastPathComponent, data: data))
            } else {
                errorText = "Non riesco a leggere \(url.lastPathComponent)."
            }
        }
    }

    private func addPhotos(_ items: [PhotosPickerItem]) async {
        photos = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                errorText = "Non riesco a leggere una delle foto."
                continue
            }
            let suffix = item.supportedContentTypes.first?.preferredFilenameExtension ?? "jpg"
            add(OutgoingFile(name: "Foto \(draft.files.count + 1).\(suffix)", data: data))
        }
    }

    private func add(_ file: OutgoingFile) {
        let total = draft.files.reduce(file.data.count) { $0 + $1.data.count }
        if total > ComposeView.maximumSize {
            errorText = "\(file.name) non è stato aggiunto: gli allegati possono arrivare a 18 MB in tutto."
        } else {
            draft.files.append(file)
        }
    }

    private func write() async {
        isWriting = true
        errorText = nil
        defer { isWriting = false }
        let current = draft.text
        do {
            let text = try await Gemini.ask(
                "RICHIESTA:\n\(request)\n\nOGGETTO:\n\(draft.subject)\n\nTESTO ATTUALE:\n\(current)",
                instructions: "Scrivi un'email seguendo la richiesta. Se c'è già un testo, parti da quello "
                    + "e conserva la firma e il messaggio inoltrato. Usa l'italiano se non è chiesta un'altra lingua. "
                    + "Restituisci solo il testo finale, senza oggetto. " + Gemini.safety
            )
            if draft.text == current {
                draft.text = text
                request = ""
            } else {
                errorText = "Hai modificato il testo mentre Gemini scriveva, quindi l'ho lasciato com'era."
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func makeMail() throws -> OutgoingMail {
        let recipients = try SMTPClient.recipients(from: draft.to)
        let copies: [String] = try draft.cc.trimmed.isEmpty ? [] : SMTPClient.recipients(from: draft.cc)
        return OutgoingMail(
            recipients: recipients,
            subject: draft.subject,
            text: draft.text,
            inReplyTo: draft.inReplyTo,
            references: draft.references,
            cc: copies,
            files: draft.files
        )
    }

    /// Affida il messaggio alla posta in uscita, che aspetta qualche secondo prima di spedirlo.
    private func send() {
        errorText = nil
        do {
            Outbox.shared.submit(try makeMail(), draft: draft, account: account)
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
