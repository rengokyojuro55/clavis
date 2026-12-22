import SwiftUI

/// Uno spostamento che si può ancora annullare.
struct UndoMove: Identifiable {
    let id = UUID()
    var text: String
    var gmailIDs: [String]
    var target: MailFolder
}

struct ThreadSection: Identifiable {
    /// Quante righe mostra un gruppo chiuso.
    static let bundlePreview = 3

    var id: String
    var threads: [MailThread]
    var title: String?
    var symbol: String?
    var isBundle = false
    var isAsleep = false

    init(
        id: String, threads: [MailThread], symbol: String? = nil, isBundle: Bool = false, isAsleep: Bool = false
    ) {
        self.id = id
        self.threads = threads
        self.symbol = symbol
        self.isBundle = isBundle
        self.isAsleep = isAsleep
    }

    /// Le conversazioni divise per giorno.
    static func byDay(_ threads: [MailThread]) -> [ThreadSection] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var result: [ThreadSection] = []
        for thread in threads {
            let day = calendar.startOfDay(for: thread.date)
            let age = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            let title: String
            if age <= 0 {
                title = "Oggi"
            } else if age == 1 {
                title = "Ieri"
            } else if age < 7 {
                title = "Ultimi 7 giorni"
            } else if age < 30 {
                title = "Ultimi 30 giorni"
            } else {
                title = "Meno recenti"
            }
            if let last = result.last, last.id == title {
                result[result.count - 1].threads.append(thread)
            } else {
                result.append(ThreadSection(id: title, threads: [thread]))
            }
        }
        return result
    }
}

/// L'elenco di una cartella e le azioni sulle sue conversazioni.
@MainActor
final class MailListModel: ObservableObject {
    @Published private(set) var threads: [MailThread] = []
    @Published private(set) var isLoading = false
    @Published private(set) var hasMore = false
    @Published private(set) var hasLoaded = false
    @Published private(set) var category = MailCategory.all
    @Published private(set) var filters: Set<MailFilter> = []
    /// L'ultimo aggiornamento non è riuscito e si vede la posta salvata.
    @Published private(set) var isStale = false
    @Published var undo: UndoMove?
    @Published var errorText: String?

    let folder: MailFolder
    let account: Account
    private var limit = 50
    private var searchText = ""
    private var generation = 0
    /// Anteprime già note, per identificativo di Gmail.
    private var previews: [String: String] = [:]
    private var prefetch: Task<Void, Never>?

    init(folder: MailFolder, account: Account, category: MailCategory = .all) {
        self.folder = folder
        self.account = account
        self.category = category
        if category != .all { return }
        let saved = MailCache.headers(folder: folder, account: account.email)
        threads = MailThread.group(saved)
        for header in saved where !header.preview.isEmpty {
            previews[header.gmailID] = header.preview
        }
    }

    var unread: Int { threads.filter { !$0.isRead }.count }

    private var query: MailQuery {
        MailQuery(category: category, filters: filters, text: searchText)
    }

    var isFiltered: Bool { !query.isEmpty }

    // MARK: Caricamento

    func reload() async {
        generation += 1
        let current = generation
        let wanted = query
        isLoading = true
        do {
            let result = try await account.client.headers(in: folder, limit: limit, query: wanted)
            if current != generation { return }
            var headers = result.headers
            fillPreviews(&headers)
            threads = MailThread.group(headers)
            if folder == .inbox, Organizer.shared.owner == account.email { Organizer.shared.refresh(with: threads) }
            hasMore = result.hasMore
            isStale = false
            if folder == .inbox, wanted.isEmpty { Notifier.remember(result.headers, account: account.email) }
            isLoading = false
            hasLoaded = true
            await loadPreviews(for: headers, generation: current)
            if current != generation { return }
            if wanted.isEmpty {
                fillPreviews(&headers)
                MailCache.saveHeaders(Array(headers.suffix(100)), folder: folder, account: account.email)
                startPrefetch()
            }
        } catch {
            if current != generation { return }
            if case MailError.network = error, !threads.isEmpty {
                isStale = true
            } else {
                errorText = error.localizedDescription
            }
        }
        isLoading = false
        hasLoaded = true
    }

    private func fillPreviews(_ headers: inout [MailHeader]) {
        for index in headers.indices {
            headers[index].preview = previews[headers[index].gmailID] ?? ""
        }
    }

    /// Se le anteprime non arrivano l'elenco resta valido, quindi niente errori.
    private func loadPreviews(for headers: [MailHeader], generation current: Int) async {
        let missing = headers.filter { previews[$0.gmailID] == nil }.sorted { $0.date > $1.date }.map { $0.uid }
        // Prima quelle in cima allo schermo.
        for part in [Array(missing.prefix(12)), Array(missing.dropFirst(12))] where !part.isEmpty {
            guard let found = try? await account.client.previews(of: part, in: folder) else { return }
            previews.merge(found) { _, new in new }
            if current != generation { return }
            for index in threads.indices {
                fillPreviews(&threads[index].messages)
            }
        }
    }

    /// In Wi-Fi scarica in anticipo le prime conversazioni, che così si aprono subito.
    private func startPrefetch() {
        prefetch?.cancel()
        if folder != .inbox || NetworkMonitor.shared.isExpensive || !NetworkMonitor.shared.isOnline { return }
        let wanted = Array(threads.prefix(8))
        let account = self.account
        prefetch = Task {
            for thread in wanted {
                if Task.isCancelled { return }
                let known = Set(await MailCache.conversation(id: thread.id, account: account.email).map { $0.header.gmailID })
                if thread.messages.allSatisfy({ known.contains($0.gmailID) }) { continue }
                guard let found = try? await account.reader.conversation(thread, from: .inbox) else { return }
                if !found.isEmpty { await MailCache.saveConversation(found, id: thread.id, account: account.email) }
            }
        }
    }

    func loadMore() async {
        limit += 50
        await reload()
    }

    func search(_ text: String) async {
        if text.trimmed == searchText { return }
        searchText = text.trimmed
        await restart()
    }

    func select(_ category: MailCategory) async {
        if category == self.category { return }
        self.category = category
        await restart()
    }

    func toggle(_ filter: MailFilter) async {
        if filters.contains(filter) {
            filters.remove(filter)
        } else {
            filters.insert(filter)
        }
        await restart()
    }

    private func restart() async {
        limit = 50
        threads = []
        hasMore = false
        hasLoaded = false
        await reload()
    }

    // MARK: Azioni

    func setRead(_ selected: [MailThread], _ read: Bool) async {
        for thread in selected {
            change(thread.id) { $0.isRead = read }
        }
        let uids = selected.flatMap { $0.uids }
        await attempt {
            try await self.account.client.setFlag("\\Seen", on: read, uids: uids, in: self.folder)
        }
    }

    /// Aggiorna solo l'elenco: i messaggi sono già stati segnati sul server.
    func showAsRead(_ threadID: String) {
        change(threadID) { $0.isRead = true }
    }

    func toggleFlag(_ thread: MailThread) async {
        let on = !thread.isFlagged
        let uids = on ? Array(thread.uids.suffix(1)) : thread.uids
        change(thread.id) { header in
            if uids.contains(header.uid) { header.isFlagged = on }
        }
        await attempt {
            try await self.account.client.setFlag("\\Flagged", on: on, uids: uids, in: self.folder)
        }
    }

    /// In Gmail aggiunge l'etichetta; altrove le etichette sono cartelle, quindi sposta.
    func file(_ thread: MailThread, in label: MailFolder) async {
        if !account.isGmail {
            await move([thread], to: label)
            return
        }
        await attempt {
            try await self.account.client.addLabel(label, to: thread.uids, in: self.folder)
        }
    }

    func move(_ selected: [MailThread], to target: MailFolder) async {
        if selected.isEmpty { return }
        let ids = Set(selected.map { $0.id })
        withAnimation { threads.removeAll { ids.contains($0.id) } }
        if folder == .inbox { Organizer.shared.forget(ids) }
        let verb: String
        switch target {
        case .all: verb = "Archiviata"
        case .trash: verb = "Nel cestino"
        default: verb = "Spostata"
        }
        let move = UndoMove(
            text: selected.count == 1 ? verb : "\(verb) · \(selected.count) conversazioni",
            gmailIDs: selected.flatMap { $0.messages }.map { $0.gmailID }.filter { !$0.isEmpty },
            target: target
        )
        await attempt {
            try await self.account.client.move(selected.flatMap { $0.uids }, from: self.folder, to: target)
            withAnimation { self.undo = move }
        }
    }

    func revert(_ move: UndoMove) async {
        withAnimation { undo = nil }
        do {
            try await account.client.restore(move.gmailIDs, from: move.target, to: folder)
        } catch {
            errorText = error.localizedDescription
        }
        await reload()
    }

    private func change(_ id: String, _ edit: (inout MailHeader) -> Void) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        var copy = threads[index]
        for position in copy.messages.indices {
            edit(&copy.messages[position])
        }
        threads[index] = copy
    }

    /// Se il server rifiuta, mostra l'errore e riporta l'elenco allo stato reale.
    private func attempt(_ work: () async throws -> Void) async {
        generation += 1 // un caricamento già in corso avrebbe dati superati
        isLoading = false
        hasLoaded = true
        do {
            try await work()
        } catch {
            let message = error.localizedDescription
            await reload()
            errorText = message
        }
    }
}
