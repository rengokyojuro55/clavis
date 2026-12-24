import Security
import SwiftUI

struct SavedAccount: Codable {
    var email: String
    var password: String
    var server: MailServer
}

/// Gli account e le password, custoditi nel Portachiavi di questo iPhone.
enum Keychain {
    private static let service = "app.lettera.accounts"
    /// La versione con un solo account Gmail.
    private static let oldService = "app.lettera.gmail"

    private static func query(_ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    static func save(_ accounts: [SavedAccount]) -> Bool {
        guard let data = try? JSONEncoder().encode(accounts) else { return false }
        let status = SecItemUpdate(
            query(service) as CFDictionary, [kSecValueData as String: data] as CFDictionary
        )
        if status == errSecSuccess { return true }
        var item = query(service)
        item[kSecAttrAccount as String] = "accounts"
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func load() -> [SavedAccount] {
        if let item = read(service), let data = item[kSecValueData as String] as? Data,
           let accounts = try? JSONDecoder().decode([SavedAccount].self, from: data) {
            return accounts
        }
        guard let item = read(oldService), let email = item[kSecAttrAccount as String] as? String,
              let data = item[kSecValueData as String] as? Data
        else { return [] }
        let account = SavedAccount(email: email, password: String(decoding: data, as: UTF8.self), server: .gmail)
        if save([account]) { SecItemDelete(query(oldService) as CFDictionary) }
        return [account]
    }

    private static func read(_ service: String) -> [String: Any]? {
        var request = query(service)
        request[kSecReturnData as String] = true
        request[kSecReturnAttributes as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? [String: Any]
    }
}

/// Un account collegato.
final class Account: Identifiable {
    let saved: SavedAccount
    let client: IMAPClient
    /// Una seconda connessione per aprire messaggi e allegati, così un download non blocca l'elenco.
    let reader: IMAPClient

    var id: String { saved.email }
    var email: String { saved.email }
    var isGmail: Bool { saved.server.isGmail }

    init(_ saved: SavedAccount) {
        self.saved = saved
        client = IMAPClient(saved)
        reader = IMAPClient(saved)
    }

    /// Le cartelle che hanno senso per questo servizio.
    var folders: [MailFolder] {
        isGmail ? MailFolder.system : [.inbox, .sent, .drafts, .all, .spam, .trash]
    }

    func title(of folder: MailFolder) -> String {
        folder == .all && !isGmail ? "Archivio" : folder.title
    }

    func expireConnections() async {
        await client.expire()
        await reader.expire()
    }

    func disconnect() async {
        await client.disconnect()
        await reader.disconnect()
    }

    func send(_ mail: OutgoingMail) async throws {
        let raw = try await SMTPClient.send(mail, account: saved)
        // Gmail salva da sé la copia in Inviati. L'email è già partita: se la copia non riesce non è un errore.
        if !isGmail { try? await client.saveSentCopy(raw) }
    }
}

@MainActor
final class Session: ObservableObject {
    @Published private(set) var accounts: [Account]
    @Published private(set) var account: Account?
    @Published var unread = 0
    /// Cresce quando arriva posta nuova, così l'elenco si aggiorna.
    @Published private(set) var arrivals = 0
    @Published private(set) var labels: [MailFolder] = []
    @Published private(set) var unreadByFolder: [MailFolder: Int] = [:]
    @Published private(set) var unreadByCategory: [MailCategory: Int] = [:]

    private static let activeKey = "activeAccount"

    init() {
        let all = Keychain.load().map { Account($0) }
        let active = UserDefaults.standard.string(forKey: Session.activeKey)
        accounts = all
        account = all.first { $0.email == active } ?? all.first
        if let email = account?.email { Organizer.shared.open(email) }
        RemoteImages.keepChoice(hasAccounts: !all.isEmpty)
    }

    func add(email: String, password: String, server: MailServer) async throws {
        let cleanEmail = email.trimmed.lowercased()
        guard try SMTPClient.recipients(from: cleanEmail).count == 1 else { throw MailError.badAddress(cleanEmail) }
        let candidate = Account(SavedAccount(email: cleanEmail, password: password, server: server))
        try await candidate.client.verify()
        try await SMTPClient.verify(candidate.saved)
        let all = accounts.filter { $0.email != cleanEmail } + [candidate]
        guard Keychain.save(all.map { $0.saved }) else {
            throw MailError.server("accesso riuscito, ma il Portachiavi non ha salvato la password")
        }
        Outbox.shared.welcome(cleanEmail)
        accounts = all
        activate(candidate)
    }

    func activate(_ next: Account) {
        if account === next { return }
        UserDefaults.standard.set(next.email, forKey: Session.activeKey)
        Organizer.shared.open(next.email)
        unread = 0
        labels = []
        unreadByFolder = [:]
        unreadByCategory = [:]
        account = next
    }

    func remove(_ old: Account) {
        let rest = accounts.filter { $0 !== old }
        _ = Keychain.save(rest.map { $0.saved })
        Notifier.reset(old.email)
        MailCache.clear(old.email)
        Outbox.shared.erase(old.email)
        Organizer.shared.erase(old.email)
        accounts = rest
        if account === old {
            if let next = rest.first {
                activate(next)
            } else {
                account = nil
                unread = 0
                labels = []
                unreadByFolder = [:]
                unreadByCategory = [:]
            }
        }
        Task { await old.disconnect() }
    }

    /// Con l'app aperta, controlla la posta di tutti gli account ogni 45 secondi.
    func watchInbox() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            for item in accounts {
                if Task.isCancelled { return }
                guard let result = try? await item.client.headers(in: .inbox, limit: 20) else { continue }
                if await Notifier.announce(result.headers, account: item.email), item === account { arrivals += 1 }
            }
        }
    }

    func loadOverview() async {
        guard let current = account, let result = try? await current.client.overview(), current === account
        else { return }
        labels = result.labels
        unreadByFolder = result.unread
        guard let categories = try? await current.client.unreadByCategory(), current === account else { return }
        unreadByCategory = categories
    }
}
