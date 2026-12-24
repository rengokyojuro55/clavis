import SwiftUI

/// Trattiene un messaggio per qualche secondo prima di spedirlo, così si può annullare.
@MainActor
final class Outbox: ObservableObject {
    static let shared = Outbox()
    static let delay = 8

    struct Item: Identifiable {
        let id = UUID()
        var mail: OutgoingMail
        var draft: ComposeDraft
        var account: Account
    }

    /// Un'email non partita, conservata sul telefono finché non parte o la elimini.
    struct Waiting: Identifiable, Codable {
        var id = UUID()
        var mail: OutgoingMail
        var draft: ComposeDraft
        var email: String
        var reason: String
        /// Falso quando potrebbe essere già arrivata: allora decidi tu, per non mandarla due volte.
        var retriesAlone: Bool
    }

    @Published private(set) var pending: Item?
    @Published private(set) var waiting: [Waiting] = Outbox.load()
    @Published private(set) var sending: Set<UUID> = []
    /// Una bozza da riaprire, perché annullata o da correggere.
    @Published var reopened: ComposeDraft?
    @Published var failure: String?
    private var timer: Task<Void, Never>?
    /// Gli account tolti: se un loro invio in corso fallisce, l'email non va conservata.
    private var removed: Set<String> = []

    func submit(_ mail: OutgoingMail, draft: ComposeDraft, account: Account) {
        flush()
        withAnimation { pending = Item(mail: mail, draft: draft, account: account) }
        timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(Outbox.delay) * 1_000_000_000)
            if !Task.isCancelled { flush() }
        }
    }

    func cancel() {
        guard let item = pending else { return }
        timer?.cancel()
        withAnimation { pending = nil }
        reopen(item.draft)
    }

    /// Spedisce subito ciò che è in attesa, anche mentre l'app va in background.
    func flush() {
        guard let item = pending else { return }
        timer?.cancel()
        withAnimation { pending = nil }
        let background = UIApplication.shared.beginBackgroundTask(withName: "Invio email")
        Task {
            do {
                try await item.account.send(item.mail)
            } catch where removed.contains(item.account.email) {
                // L'account non c'è più: dell'email non deve restare niente.
            } catch {
                keep(Waiting(
                    mail: item.mail, draft: item.draft, email: item.account.email,
                    reason: error.localizedDescription, retriesAlone: Outbox.isSafe(error)
                ))
                failure = error.localizedDescription + " La trovi in Cartelle, Posta in uscita."
            }
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    // MARK: Posta in uscita

    func retry(_ item: Waiting, accounts: [Account]) async {
        guard let account = accounts.first(where: { $0.email == item.email }),
              waiting.contains(where: { $0.id == item.id }), sending.insert(item.id).inserted
        else { return }
        defer { sending.remove(item.id) }
        do {
            try await account.send(item.mail)
            remove(item)
        } catch {
            var copy = item
            copy.reason = error.localizedDescription
            copy.retriesAlone = Outbox.isSafe(error)
            keep(copy)
        }
    }

    /// Quando torna la rete riprova ciò che sicuramente non era partito.
    func retryAll(accounts: [Account]) async {
        for item in waiting where item.retriesAlone {
            await retry(item, accounts: accounts)
        }
    }

    func edit(_ item: Waiting) {
        remove(item)
        reopen(item.draft)
    }

    func remove(_ item: Waiting) {
        withAnimation { waiting.removeAll { $0.id == item.id } }
        save()
    }

    /// Quante email di un account non sono ancora partite.
    func count(of email: String) -> Int {
        waiting.filter { $0.email == email }.count + (pending?.account.email == email ? 1 : 0)
    }

    /// Togliendo un account spariscono anche le sue email non partite.
    func erase(_ email: String) {
        removed.insert(email)
        if pending?.account.email == email {
            timer?.cancel()
            withAnimation { pending = nil }
        }
        withAnimation { waiting.removeAll { $0.email == email } }
        save()
    }

    func welcome(_ email: String) {
        removed.remove(email)
    }

    private func keep(_ item: Waiting) {
        if removed.contains(item.email) { return }
        if let index = waiting.firstIndex(where: { $0.id == item.id }) {
            waiting[index] = item
        } else {
            waiting.append(item)
        }
        save()
    }

    private static func isSafe(_ error: Error) -> Bool {
        if case MailError.network = error { return true }
        return false
    }

    private static var file: URL {
        URL.applicationSupportDirectory.appendingPathComponent("uscita.json")
    }

    private static func load() -> [Waiting] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        return (try? JSONDecoder().decode([Waiting].self, from: data)) ?? []
    }

    private func save() {
        try? FileManager.default.createDirectory(
            at: URL.applicationSupportDirectory, withIntermediateDirectories: true
        )
        if let data = try? JSONEncoder().encode(waiting) {
            try? data.write(to: Outbox.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }

    private func reopen(_ draft: ComposeDraft) {
        var copy = draft
        copy.isReopened = true
        copy.notice = nil
        reopened = copy
    }
}

struct OutboxBanner: View {
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Invio in corso…").font(.subheadline)
            Spacer()
            Button("Annulla", action: cancel).font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .glassy(in: Capsule())
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}
