import Foundation

enum MailError: LocalizedError {
    case network
    case auth
    case server(String)
    case badAddress(String)
    case maybeSent

    var errorDescription: String? {
        switch self {
        case .network:
            return "Connessione alla posta non riuscita. Controlla la rete e riprova."
        case .auth:
            return "Accesso rifiutato. Controlla indirizzo e password: Gmail, Libero, iCloud e Yahoo vogliono una password per le app, non quella normale."
        case .server(let text):
            return "Il server di posta ha risposto con un errore: \(text)"
        case .badAddress(let text):
            return "Indirizzo non valido: \(text)"
        case .maybeSent:
            return "La connessione è caduta durante l'invio. Controlla in Inviati prima di riprovare."
        }
    }
}

/// Le cartelle di Gmail. I nomi reali dipendono dalla lingua, quindi si trovano tramite l'attributo.
enum MailFolder: Identifiable, Hashable {
    case inbox, starred, important, sent, drafts, all, spam, trash
    case label(name: String, path: String)

    static let system: [MailFolder] = [.inbox, .starred, .important, .sent, .drafts, .all, .spam, .trash]

    var id: String {
        if case .label(_, let path) = self { return "label/" + path }
        return title
    }

    var title: String {
        switch self {
        case .inbox: return "Posta in arrivo"
        case .starred: return "Speciali"
        case .important: return "Importanti"
        case .sent: return "Inviati"
        case .drafts: return "Bozze"
        case .all: return "Tutti i messaggi"
        case .spam: return "Spam"
        case .trash: return "Cestino"
        case .label(let name, _): return name
        }
    }

    var symbol: String {
        switch self {
        case .inbox: return "tray.fill"
        case .starred: return "star.fill"
        case .important: return "bookmark.fill"
        case .sent: return "paperplane.fill"
        case .drafts: return "doc.fill"
        case .all: return "archivebox.fill"
        case .spam: return "exclamationmark.octagon.fill"
        case .trash: return "trash.fill"
        case .label: return "tag.fill"
        }
    }

    /// L'attributo IMAP che identifica la cartella, in minuscolo.
    var attribute: String? {
        switch self {
        case .inbox, .label: return nil
        case .starred: return "\\flagged"
        case .important: return "\\important"
        case .sent: return "\\sent"
        case .drafts: return "\\drafts"
        case .all: return "\\all"
        case .spam: return "\\junk"
        case .trash: return "\\trash"
        }
    }
}

/// Le categorie con cui Gmail divide la posta in arrivo.
enum MailCategory: String, CaseIterable, Identifiable {
    case all, primary, promotions, social, updates, forums
    case purchases, snoozed, scheduled

    /// Quelle nella barra sopra la posta in arrivo.
    static let bar: [MailCategory] = [.all, .primary, .promotions, .social, .updates, .forums]
    /// Quelle in cima alle cartelle.
    static let main: [MailCategory] = [.primary, .social, .promotions, .updates, .forums]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tutte"
        case .primary: return "Principale"
        case .promotions: return "Promozioni"
        case .social: return "Social"
        case .updates: return "Aggiornamenti"
        case .forums: return "Forum"
        case .purchases: return "Acquisti"
        case .snoozed: return "Posticipati"
        case .scheduled: return "In programma"
        }
    }

    var symbol: String {
        switch self {
        case .all: return "tray.full.fill"
        case .primary: return "person.fill"
        case .promotions: return "tag.fill"
        case .social: return "person.2.fill"
        case .updates: return "bell.fill"
        case .forums: return "bubble.left.and.bubble.right.fill"
        case .purchases: return "bag.fill"
        case .snoozed: return "clock.fill"
        case .scheduled: return "calendar.badge.clock"
        }
    }

    /// La ricerca Gmail corrispondente.
    var query: String {
        switch self {
        case .all: return ""
        case .snoozed, .scheduled: return "in:" + rawValue
        default: return "category:" + rawValue
        }
    }

    /// Dove cercarla: acquisti, posticipati e programmati stanno anche fuori dalla posta in arrivo.
    var folder: MailFolder {
        switch self {
        case .purchases, .snoozed, .scheduled: return .all
        default: return .inbox
        }
    }
}

enum MailFilter: String, CaseIterable, Identifiable {
    case unread, starred, attachments

    var id: String { rawValue }

    var title: String {
        switch self {
        case .unread: return "Solo non lette"
        case .starred: return "Solo speciali"
        case .attachments: return "Con allegati"
        }
    }

    var symbol: String {
        switch self {
        case .unread: return "envelope.badge"
        case .starred: return "star"
        case .attachments: return "paperclip"
        }
    }

    var query: String {
        switch self {
        case .unread: return "is:unread"
        case .starred: return "is:starred"
        case .attachments: return "has:attachment"
        }
    }
}

enum ReadingMode: String, CaseIterable, Identifiable {
    case chat, letter
    var id: String { rawValue }
    var title: String { self == .chat ? "Chat" : "Lettere" }
}

struct MailAddress: Hashable, Codable {
    var name: String
    var email: String
    var display: String { name.isEmpty ? email : name }
}

struct MailHeader: Identifiable, Hashable, Codable {
    var id: String
    var uid: UInt32
    var threadID: String
    /// L'identificativo di Gmail, uguale in tutte le cartelle; altrove il Message-ID.
    var gmailID: String
    var messageID: String
    var references: String
    var from: MailAddress
    var replyTo: MailAddress?
    var to: [MailAddress]
    var cc: [MailAddress]
    var subject: String
    var date: Date
    var isRead: Bool
    var isFlagged: Bool
    var isBulk: Bool
    var unsubscribe: URL?
    var hasAttachments: Bool
    var preview: String
}

struct MailAttachment: Hashable, Identifiable, Codable {
    /// La posizione fra gli allegati del messaggio.
    var id: Int
    var name: String
    var size: Int
}

extension MailHeader {
    /// La cartella sul server in cui si trova il messaggio: l'id è "cartella/uid".
    var mailbox: String {
        String(id.dropLast("\(uid)".count + 1))
    }
}

struct MailBody: Hashable, Codable {
    var text: String = ""
    var html: String?
    var attachments: [MailAttachment] = []
}

struct FullMessage: Identifiable, Hashable, Codable {
    var header: MailHeader
    var body: MailBody
    /// Scaricato solo in parte: il resto arriva dopo.
    var isPartial = false
    var id: String { header.id }
}

struct MailThread: Identifiable, Hashable, Codable {
    var id: String
    /// Dal più vecchio al più recente.
    var messages: [MailHeader]

    var subject: String {
        let text = messages.last?.subject ?? ""
        return text.isEmpty ? "(senza oggetto)" : text
    }
    var date: Date { messages.last?.date ?? Date.distantPast }
    var isRead: Bool { messages.allSatisfy { $0.isRead } }
    var hasAttachments: Bool { messages.contains { $0.hasAttachments } }
    var preview: String { messages.last?.preview ?? "" }
    var isFlagged: Bool { messages.contains { $0.isFlagged } }
    var uids: [UInt32] { messages.map { $0.uid } }

    /// Con chi si parla, dal punto di vista di chi usa l'app.
    func counterpart(me: String) -> String {
        if let other = messages.last(where: { $0.from.email.lowercased() != me }) {
            return other.from.display
        }
        if let first = messages.last?.to.first {
            return "A: " + first.display
        }
        return messages.last?.from.display ?? ""
    }

    static func group(_ headers: [MailHeader]) -> [MailThread] {
        Dictionary(grouping: headers, by: { $0.threadID })
            .map { key, value in
                MailThread(id: key, messages: value.sorted { $0.date < $1.date })
            }
            .sorted { $0.date > $1.date }
    }
}

extension String {
    var trimmed: String {
        trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension Date {
    /// Quando è arrivata: "Oggi, 14:32", "Ieri, 14:32", "12 dic, 14:32", con l'anno se è diverso.
    var shortLabel: String {
        let calendar = Calendar.current
        let time = formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(self) { return "Oggi, " + time }
        if calendar.isDateInYesterday(self) { return "Ieri, " + time }
        if calendar.isDate(self, equalTo: Date(), toGranularity: .year) {
            return formatted(.dateTime.day().month(.abbreviated)) + ", " + time
        }
        return formatted(.dateTime.day().month(.abbreviated).year()) + ", " + time
    }

    /// Per esteso, dentro la conversazione: "lun 21 dicembre 2026, 20:41".
    var fullLabel: String {
        formatted(.dateTime.weekday(.abbreviated).day().month(.wide).year())
            + ", " + formatted(date: .omitted, time: .shortened)
    }
}
