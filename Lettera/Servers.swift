import Foundation

/// Dove si trova una casella di posta.
struct MailServer: Codable, Hashable {
    var imapHost: String
    var imapPort: UInt16 = 993
    var smtpHost: String
    var smtpPort: UInt16 = 465

    /// Gmail ha funzioni sue: categorie, etichette e conversazioni già raggruppate.
    var isGmail: Bool { imapHost == "imap.gmail.com" }
    /// Sulla 587 la connessione parte in chiaro e passa subito a TLS, prima della password.
    var usesStartTLS: Bool { smtpPort == 587 }

    static let gmail = MailServer(imapHost: "imap.gmail.com", smtpHost: "smtp.gmail.com")
}

/// I servizi che Clavis conosce già.
enum MailProvider: String, CaseIterable, Identifiable {
    case gmail, libero, virgilio, icloud, yahoo, tiscali, aruba, outlook, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gmail: return "Gmail"
        case .libero: return "Libero"
        case .virgilio: return "Virgilio"
        case .icloud: return "iCloud"
        case .yahoo: return "Yahoo"
        case .tiscali: return "Tiscali"
        case .aruba: return "Aruba"
        case .outlook: return "Outlook e Hotmail"
        case .other: return "Altro account"
        }
    }

    var example: String {
        switch self {
        case .gmail: return "nome@gmail.com"
        case .libero: return "nome@libero.it"
        case .virgilio: return "nome@virgilio.it"
        case .icloud: return "nome@icloud.com"
        case .yahoo: return "nome@yahoo.it"
        case .tiscali: return "nome@tiscali.it"
        case .aruba, .other: return "nome@tuodominio.it"
        case .outlook: return "nome@outlook.it"
        }
    }

    var server: MailServer? {
        switch self {
        case .gmail: return .gmail
        case .libero: return MailServer(imapHost: "imapmail.libero.it", smtpHost: "smtp.libero.it")
        case .virgilio: return MailServer(imapHost: "in.virgilio.it", smtpHost: "out.virgilio.it")
        case .icloud: return MailServer(imapHost: "imap.mail.me.com", smtpHost: "smtp.mail.me.com", smtpPort: 587)
        case .yahoo: return MailServer(imapHost: "imap.mail.yahoo.com", smtpHost: "smtp.mail.yahoo.com")
        case .tiscali: return MailServer(imapHost: "imap.tiscali.it", smtpHost: "smtp.tiscali.it")
        case .aruba: return MailServer(imapHost: "imaps.aruba.it", smtpHost: "smtps.aruba.it")
        case .outlook, .other: return nil
        }
    }

    /// Le password per le app si copiano spesso a gruppi, con spazi che non contano.
    var usesAppPassword: Bool {
        switch self {
        case .gmail, .libero, .icloud, .yahoo: return true
        default: return false
        }
    }

    var steps: [String] {
        switch self {
        case .gmail:
            return [
                "Attiva la verifica in due passaggi del tuo account Google.",
                "Crea una password per le app e chiamala Clavis.",
                "Copia le 16 lettere e incollale qui sopra.",
            ]
        case .libero:
            return [
                "Entra in Libero Mail dal browser e apri la sezione Account.",
                "Cerca Password per App e generane una.",
                "Incollala qui sopra al posto della password normale.",
            ]
        case .virgilio:
            return ["Prova con la tua password. Se non va, genera la Password Sicura nella sezione Account di Virgilio Mail."]
        case .icloud:
            return [
                "Apri account.apple.com e vai in Accesso e sicurezza.",
                "Crea una password specifica per l'app e chiamala Clavis.",
                "Incollala qui sopra.",
            ]
        case .yahoo:
            return ["Nella sicurezza del tuo account Yahoo genera una password per le app e incollala qui sopra."]
        case .tiscali, .aruba:
            return ["Usa la password della tua casella."]
        case .outlook:
            return []
        case .other:
            return ["Trovi i nomi dei server nelle pagine di aiuto del tuo servizio, alla voce IMAP e SMTP."]
        }
    }

    var link: URL? {
        switch self {
        case .gmail: return URL(string: "https://myaccount.google.com/apppasswords")
        case .libero: return URL(string: "https://mail.libero.it")
        case .icloud: return URL(string: "https://account.apple.com")
        case .yahoo: return URL(string: "https://login.yahoo.com/account/security")
        default: return nil
        }
    }
}

/// Che cosa mostrare in un elenco: categoria, filtri e testo cercato.
struct MailQuery: Equatable {
    var category = MailCategory.all
    var filters: Set<MailFilter> = []
    var text = ""

    var isEmpty: Bool { category == .all && filters.isEmpty && text.isEmpty }

    /// Nella lingua di ricerca di Gmail.
    var gmail: String {
        let parts = [category.query] + MailFilter.allCases.filter { filters.contains($0) }.map { $0.query } + [text]
        return parts.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// I filtri nel linguaggio comune a tutti i server; il testo si aggiunge a parte.
    var standard: String {
        var parts: [String] = []
        if filters.contains(.unread) { parts.append("UNSEEN") }
        if filters.contains(.starred) { parts.append("FLAGGED") }
        return parts.joined(separator: " ")
    }
}

/// Una connessione letta a righe, qualunque sia il modo in cui diventa sicura.
protocol MailTransport: AnyObject {
    var timeout: Double { get set }
    func open() async throws
    func startTLS() async throws
    func send(_ data: Data) async throws
    func readLine() async throws -> Data
    func close()
}

extension MailTransport {
    func send(_ text: String) async throws {
        try await send(Data(text.utf8))
    }
}

/// Per i server che passano a TLS a connessione aperta, come quello di uscita di iCloud.
final class UpgradingSocket: MailTransport, @unchecked Sendable {
    // Usata da una sola operazione alla volta, come MailSocket.
    var timeout: Double = 20
    private let session = URLSession(configuration: .ephemeral)
    private let task: URLSessionStreamTask
    private var buffer = Data()

    init(host: String, port: UInt16) {
        task = session.streamTask(withHostName: host, port: Int(port))
    }

    func open() async throws {
        task.resume()
    }

    func startTLS() async throws {
        // Ciò che è arrivato in chiaro prima di TLS non è affidabile.
        buffer = Data()
        task.startSecureConnection()
    }

    func send(_ data: Data) async throws {
        do {
            try await task.write(data, timeout: timeout)
        } catch {
            throw MailError.network
        }
    }

    func readLine() async throws -> Data {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                var line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                if line.last == 13 { line.removeLast() }
                return line
            }
            let chunk: Data?
            do {
                chunk = try await task.readData(ofMinLength: 1, maxLength: 65536, timeout: timeout).0
            } catch {
                throw MailError.network
            }
            guard let data = chunk, !data.isEmpty else { throw MailError.network }
            buffer.append(data)
        }
    }

    func close() {
        task.cancel()
        session.invalidateAndCancel()
    }
}
