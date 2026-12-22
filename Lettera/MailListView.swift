import SwiftUI

/// L'elenco delle conversazioni di una cartella.
struct MailListView: View {
    @EnvironmentObject private var session: Session
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("theme") private var themeRaw = Theme.blue.rawValue
    @AppStorage("showPreviews") private var showPreviews = true
    @StateObject private var model: MailListModel
    @ObservedObject private var network = NetworkMonitor.shared
    @State private var query = ""
    @State private var draft: ComposeDraft?
    @ObservedObject private var organizer = Organizer.shared
    @AppStorage(SmartInbox.enabledKey) private var isSmart = true
    @State private var openBundles: Set<String> = []
    @State private var snoozing: MailThread?
    @State private var isSelecting = false
    @Namespace private var zoom
    @Namespace private var glass
    @State private var isAsking = false
    @State private var isAddingAccount = false
    @AppStorage(Gemini.enabledKey) private var hasGemini = false
    @State private var selection: Set<String> = []

    /// Una categoria aperta dalle cartelle: qui non si cambia.
    private let fixed: MailCategory?

    init(folder: MailFolder, account: Account, category: MailCategory? = nil) {
        fixed = category
        _model = StateObject(
            wrappedValue: MailListModel(folder: folder, account: account, category: category ?? .all)
        )
    }

    private var isShowingError: Binding<Bool> {
        Binding(
            get: { model.errorText != nil },
            set: { if !$0 { model.errorText = nil } }
        )
    }

    private var selected: [MailThread] {
        sections.flatMap { $0.threads }.filter { selection.contains($0.id) }
    }

    var body: some View {
        // Divisa in due parti: una catena unica è troppo lunga per il compilatore.
        screen
            .sheet(isPresented: $isAddingAccount) {
                SignInView(isAdding: true)
            }
            .sheet(item: $snoozing) { thread in
                SnoozeSheet { date in
                    Task {
                        if await !organizer.snooze(thread, until: date) {
                            model.errorText = "L'email è posticipata, ma senza il permesso per le notifiche non posso avvisarti."
                        }
                    }
                }
            }
            .onChange(of: network.isOnline) { _, online in
                if online { Task { await model.reload() } }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if !network.isOnline || model.isStale {
                    ConnectionBanner(isOnline: network.isOnline) {
                        Task { await model.reload() }
                    }
                }
            }
    }

    private var screen: some View {
        list
            .overlay { placeholder.allowsHitTesting(false) }
            .overlay(alignment: .bottom) { floating }
            .refreshable { await model.reload() }
            .navigationTitle(fixed?.title ?? model.account.title(of: model.folder))
            .navigationDestination(for: MailThread.self) { thread in
                ConversationView(thread: thread, list: model)
                    .navigationTransition(.zoom(sourceID: thread.id, in: zoom))
            }
            .searchable(text: $query, prompt: "Cerca")
            .onSubmit(of: .search) {
                Task { await model.search(query) }
            }
            .onChange(of: query) { _, value in
                if value.isEmpty {
                    Task { await model.search("") }
                }
            }
            .toolbar { toolbar }
            .sheet(isPresented: $isAsking) {
                GeminiChatView(
                    title: "Chiedi alla posta",
                    context: Gemini.describe(model.threads),
                    suggestions: [
                        "Riassumi le email di oggi",
                        "Quali email sono più importanti?",
                        "A chi devo ancora rispondere?",
                    ]
                )
                .navigationTransition(.zoom(sourceID: "gemini", in: zoom))
            }
            .sheet(item: $draft) { draft in
                ComposeView(account: model.account, draft: draft)
                    .navigationTransition(.zoom(sourceID: "scrivi", in: zoom))
            }
            .alert("Qualcosa non va", isPresented: isShowingError) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(model.errorText ?? "")
            }
            .task {
                if !model.hasLoaded { await model.reload() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active, model.hasLoaded {
                    Task { await model.reload() }
                }
            }
            .onChange(of: session.arrivals) { _, _ in
                if model.folder == .inbox, model.hasLoaded {
                    Task { await model.reload() }
                }
            }
            .onChange(of: model.unread) { _, count in
                if model.folder == .inbox, !model.isFiltered {
                    session.unread = count
                }
            }
    }

    private var sections: [ThreadSection] {
        guard model.folder == .inbox, !model.isFiltered else { return ThreadSection.byDay(model.threads) }
        return SmartInbox.sections(
            model.threads, organizer: organizer, isSmart: isSmart, me: model.account.email
        )
    }

    /// I gruppi chiusi mostrano poche righe; le posticipate nessuna.
    private func visible(_ section: ThreadSection) -> [MailThread] {
        if !section.isBundle || isSelecting || openBundles.contains(section.id) { return section.threads }
        return section.isAsleep ? [] : Array(section.threads.prefix(ThreadSection.bundlePreview))
    }

    private func header(_ section: ThreadSection) -> some View {
        SectionHeader(
            section: section,
            isOpen: openBundles.contains(section.id),
            toggle: {
                withAnimation {
                    if openBundles.contains(section.id) {
                        openBundles.remove(section.id)
                    } else {
                        openBundles.insert(section.id)
                    }
                }
            },
            archive: {
                Task { await model.move(section.threads, to: .all) }
            }
        )
    }

    private var list: some View {
        List {
            if model.folder == .inbox {
                if !model.isFiltered, query.isEmpty, !isSelecting {
                    InboxHero(unread: model.unread, isLoading: !model.hasLoaded)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 6, trailing: 16))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
                if model.account.isGmail, fixed == nil {
                    CategoryBar(selection: model.category) { category in
                        selection = []
                        Task { await model.select(category) }
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                }
            }
            ForEach(sections) { section in
                Section {
                    ForEach(visible(section)) { thread in
                        row(thread)
                            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    header(section)
                }
            }
            if model.hasMore {
                Button {
                    Task { await model.loadMore() }
                } label: {
                    HStack {
                        Text("Carica altri messaggi")
                        Spacer()
                        if model.isLoading { ProgressView() }
                    }
                }
                .disabled(model.isLoading)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            // Spazio perché il pulsante in basso non copra l'ultima riga.
            Color.clear
                .frame(height: 60)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
        .listStyle(.plain)
        .auraBackground()
    }

    @ViewBuilder
    private var placeholder: some View {
        if model.threads.isEmpty {
            if model.isLoading || !model.hasLoaded {
                ProgressView().controlSize(.large)
            } else if model.isFiltered {
                ContentUnavailableView(
                    "Nessun risultato",
                    systemImage: "line.3.horizontal.decrease.circle",
                    description: Text("Prova un'altra categoria o togli i filtri.")
                )
            } else {
                ContentUnavailableView(
                    "Tutto in ordine",
                    systemImage: model.folder.symbol,
                    description: Text("Qui non ci sono messaggi.")
                )
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if model.folder == .inbox, fixed == nil, !isSelecting { accountMenu }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if hasGemini, !isSelecting {
                Button {
                    isAsking = true
                } label: {
                    Image(systemName: "sparkles")
                        .symbolEffect(.bounce, value: isAsking)
                }
                .matchedTransitionSource(id: "gemini", in: zoom)
                .accessibilityLabel("Chiedi a Gemini")
                .disabled(model.threads.isEmpty)
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            if isSelecting {
                Button("Fine") { stopSelecting() }
            } else {
                Menu {
                    Button {
                        withAnimation(.smooth) { isSelecting = true }
                    } label: {
                        Label("Seleziona", systemImage: "checkmark.circle")
                    }
                    Button {
                        let unread = model.threads.filter { !$0.isRead }
                        Task { await model.setRead(unread, true) }
                    } label: {
                        Label("Segna come lette", systemImage: "envelope.open")
                    }
                    Section("Filtri") {
                        ForEach(MailFilter.allCases.filter { $0 != .attachments || model.account.isGmail }) { filter in
                            Toggle(isOn: Binding(
                                get: { model.filters.contains(filter) },
                                set: { _ in Task { await model.toggle(filter) } }
                            )) {
                                Label(filter.title, systemImage: filter.symbol)
                            }
                        }
                    }
                } label: {
                    Image(systemName: model.filters.isEmpty
                        ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Opzioni e filtri")
            }
        }
    }

    private var accountMenu: some View {
        Menu {
            Section("Account") {
                ForEach(session.accounts) { item in
                    Button {
                        session.activate(item)
                    } label: {
                        if item === model.account {
                            Label(item.email, systemImage: "checkmark")
                        } else {
                            Text(item.email)
                        }
                    }
                }
            }
            Button {
                isAddingAccount = true
            } label: {
                Label("Aggiungi account", systemImage: "plus")
            }
        } label: {
            AvatarView(name: model.account.email, size: 30)
        }
        .accessibilityLabel("Cambia account")
    }

    // MARK: Parte bassa

    private var floating: some View {
        GlassGroup(spacing: 24) {
            VStack(alignment: .trailing, spacing: 12) {
                if isSelecting {
                    selectionBar
                } else {
                    composeButton
                    if let undo = model.undo {
                        undoBanner(undo)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private var composeButton: some View {
        Button {
            draft = ComposeDraft()
        } label: {
            Label("Scrivi", systemImage: "square.and.pencil")
                .font(.headline)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .glassy(in: Capsule(), tint: Theme.named(themeRaw).color, isInteractive: true)
                .glassID("azione", in: glass)
        }
        .buttonStyle(PressStyle())
        .matchedTransitionSource(id: "scrivi", in: zoom)
    }

    private func undoBanner(_ undo: UndoMove) -> some View {
        HStack {
            Text(undo.text).font(.subheadline)
            Spacer()
            Button("Annulla") {
                Task { await model.revert(undo) }
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassy(in: Capsule())
        .glassID("annulla", in: glass)
        .task(id: undo.id) {
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if !Task.isCancelled, model.undo?.id == undo.id {
                withAnimation { model.undo = nil }
            }
        }
    }

    private var selectionBar: some View {
        HStack {
            barButton("Letta", "envelope.open") { await model.setRead($0, true) }
            barButton("Non letta", "envelope.badge") { await model.setRead($0, false) }
            if model.folder == .trash || model.folder == .spam {
                barButton("In arrivo", "tray.and.arrow.down") { await model.move($0, to: .inbox) }
            } else {
                if model.folder == .inbox {
                    barButton("Archivia", "archivebox") { await model.move($0, to: .all) }
                }
                barButton("Cestino", "trash") { await model.move($0, to: .trash) }
            }
        }
        .padding(.vertical, 10)
        .glassy(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .glassID("azione", in: glass)
    }

    private func barButton(
        _ title: String, _ symbol: String, _ action: @escaping ([MailThread]) async -> Void
    ) -> some View {
        Button {
            let threads = selected
            stopSelecting()
            Task { await action(threads) }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 18))
                Text(title).font(.caption2)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(selection.isEmpty)
    }

    private func stopSelecting() {
        withAnimation(.smooth) {
            isSelecting = false
            selection = []
        }
    }

    // MARK: Righe

    @ViewBuilder
    private func row(_ thread: MailThread) -> some View {
        let content = ThreadRow(
            thread: thread,
            name: thread.counterpart(me: model.account.email),
            showPreview: showPreviews
        )
        if isSelecting {
            Button {
                withAnimation(.snappy) {
                    if selection.contains(thread.id) {
                        selection.remove(thread.id)
                    } else {
                        selection.insert(thread.id)
                    }
                }
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: selection.contains(thread.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(.tint)
                        .contentTransition(.symbolEffect(.replace))
                    content
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            content
                // Il collegamento sta dietro la scheda, così non compare la freccia.
                .background { NavigationLink(value: thread) { EmptyView() }.opacity(0) }
                .matchedTransitionSource(id: thread.id, in: zoom) { source in
                    source.clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .easingAtEdges()
                .contextMenu { contextActions(thread) }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    Button {
                        Task { await model.setRead([thread], !thread.isRead) }
                    } label: {
                        Label(
                            thread.isRead ? "Non letta" : "Letta",
                            systemImage: thread.isRead ? "envelope.badge" : "envelope.open"
                        )
                    }
                    .tint(.blue)
                    Button {
                        Task { await model.toggleFlag(thread) }
                    } label: {
                        Label("Speciale", systemImage: thread.isFlagged ? "star.slash" : "star")
                    }
                    .tint(.orange)
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    trailingActions(thread)
                }
        }
    }

    @ViewBuilder
    private func contextActions(_ thread: MailThread) -> some View {
        if model.folder == .inbox {
            Button {
                withAnimation { organizer.togglePin(thread) }
            } label: {
                Label(
                    organizer.isPinned(thread) ? "Togli dalle fissate" : "Fissa in alto",
                    systemImage: organizer.isPinned(thread) ? "pin.slash" : "pin"
                )
            }
            if organizer.snoozed.contains(where: { $0.thread.id == thread.id }) {
                Button {
                    withAnimation { organizer.wake(thread.id) }
                } label: {
                    Label("Riporta subito in arrivo", systemImage: "clock.arrow.circlepath")
                }
            } else {
                Button {
                    snoozing = thread
                } label: {
                    Label("Posticipa", systemImage: "clock")
                }
            }
            Button {
                withAnimation { organizer.togglePriority(thread, me: model.account.email) }
            } label: {
                let isPriority = organizer.isPriority(thread, me: model.account.email)
                Label(
                    isPriority ? "Togli priorità al mittente" : "Mittente prioritario",
                    systemImage: isPriority ? "star.circle.fill" : "star.circle"
                )
            }
        }
    }

    @ViewBuilder
    private func trailingActions(_ thread: MailThread) -> some View {
        if model.folder == .trash || model.folder == .spam {
            Button {
                Task { await model.move([thread], to: .inbox) }
            } label: {
                Label("In arrivo", systemImage: "tray.and.arrow.down")
            }
            .tint(.green)
        } else {
            if model.folder == .inbox {
                Button {
                    Task { await model.move([thread], to: .all) }
                } label: {
                    Label("Fatto", systemImage: "checkmark")
                }
                .tint(.green)
                Button {
                    snoozing = thread
                } label: {
                    Label("Posticipa", systemImage: "clock")
                }
                .tint(.indigo)
            }
            Button {
                Task { await model.move([thread], to: .trash) }
            } label: {
                Label("Cestino", systemImage: "trash")
            }
            .tint(.red)
        }
    }
}

struct CategoryBar: View {
    let selection: MailCategory
    let select: (MailCategory) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 4) {
                HStack(spacing: 8) {
                ForEach(MailCategory.bar) { category in
                    let isOn = category == selection
                    Button {
                        select(category)
                    } label: {
                        Label(category.title, systemImage: category.symbol)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .foregroundStyle(isOn ? Color.white : Color.primary)
                            .glassy(in: Capsule(), tint: isOn ? category.color : nil, isInteractive: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            }
        }
        .scrollClipDisabled()
        .animation(.snappy, value: selection)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

struct ThreadRow: View {
    let thread: MailThread
    let name: String
    let showPreview: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AvatarView(name: name)
                .overlay(alignment: .topLeading) {
                    if !thread.isRead {
                        Circle()
                            .fill(.tint)
                            .frame(width: 13, height: 13)
                            .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                    }
                }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(name)
                        .font(.headline.weight(thread.isRead ? .medium : .bold))
                        .lineLimit(1)
                    if thread.messages.count > 1 {
                        Text("\(thread.messages.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.secondary)
                    }
                    Spacer(minLength: 4)
                    Text(thread.date.shortLabel)
                        .font(.footnote)
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(Color.secondary)
                }
                HStack(spacing: 6) {
                    Text(thread.subject)
                        .font(.subheadline.weight(thread.isRead ? .regular : .semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if thread.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                    }
                    if thread.isFlagged {
                        Image(systemName: "star.fill")
                            .font(.caption)
                            .foregroundStyle(Color.orange)
                    }
                }
                if showPreview, !thread.preview.isEmpty {
                    Text(thread.preview)
                        .font(.subheadline)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(14)
        .background {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground).opacity(thread.isRead ? 0.55 : 0.92))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
