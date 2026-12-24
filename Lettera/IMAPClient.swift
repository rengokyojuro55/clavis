import Foundation

/// Parla con il server IMAP di un account. Le operazioni passano una alla volta sulla stessa connessione.
actor IMAPClient {
    private let account: SavedAccount
    private let isGmail: Bool
    private var canMove = false
    private var canExpungeByUID = false
    private var socket: MailSocket?
    private var lastUsed = Date.distantPast
    private var tagNumber = 0
    private var paths: [MailFolder: String] = [:]
    private var labels: [MailFolder] = []
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private static let headerFields =
        "BODY.PEEK[HEADER.FIELDS (FROM TO REPLY-TO SUBJECT DATE MESSAGE-ID REFERENCES IN-REPLY-TO CC LIST-UNSUBSCRIBE CONTENT-TYPE CONTENT-TRANSFER-ENCODING)]"
    private static let firstBytes = 150_000
    private static let maximumBytes = 4_000_000

    init(_ account: SavedAccount) {
        self.account = account
        isGmail = account.server.isGmail
    }

    /// I campi che esistono solo in Gmail.
    private var gmailFields: String { isGmail ? "X-GM-THRID X-GM-MSGID " : "" }

    // MARK: Operazioni

    /// Entra e trova le cartelle: serve anche a verificare le credenziali.
    func verify() async throws {
        try await perform { }
    }

    /// In background iOS chiude le connessioni: al ritorno conviene aprirne subito una nuova.
    func expire() {
        lastUsed = Date.distantPast
    }

    func disconnect() {
        socket?.close()
        socket = nil
    }

    /// Le intestazioni dei messaggi più recenti, e se ce ne sono altri.
    func headers(in folder: MailFolder, limit: Int, query: MailQuery = MailQuery()) async throws -> (headers: [MailHeader], hasMore: Bool) {
        try await perform {
            let path = try self.path(for: folder)
            let total = try await self.select(path)
            let set: String
            let hasMore: Bool
            let command: String
            if query.isEmpty {
                if total == 0 { return ([], false) }
                set = "\(max(1, total - limit + 1)):\(total)"
                hasMore = total > limit
                command = "FETCH"
            } else {
                let found = try await self.find(query)
                if found.isEmpty { return ([], false) }
                set = found.suffix(limit).map { String($0) }.joined(separator: ",")
                hasMore = found.count > limit
                command = "UID FETCH"
            }
            let responses = try await self.run(
                "\(command) \(set) (UID FLAGS \(self.gmailFields)INTERNALDATE \(IMAPClient.headerFields))"
            )
            let headers = responses.compactMap { IMAPClient.message(from: $0, path: path)?.header }
            return (headers, hasMore)
        }
    }

    /// Le anteprime si chiedono a parte, così l'elenco compare subito.
    func previews(of uids: [UInt32], in folder: MailFolder) async throws -> [String: String] {
        if uids.isEmpty { return [:] }
        return try await perform {
            let path = try self.path(for: folder)
            _ = try await self.select(path)
            let responses = try await self.run(
                "UID FETCH \(IMAPClient.set(uids)) (UID \(self.gmailFields)"
                    + "BODY.PEEK[HEADER.FIELDS (MESSAGE-ID CONTENT-TYPE CONTENT-TRANSFER-ENCODING)] BODY.PEEK[TEXT]<0.2500>)"
            )
            var result: [String: String] = [:]
            for response in responses {
                if let header = IMAPClient.message(from: response, path: path)?.header {
                    result[header.gmailID] = header.preview
                }
            }
            return result
        }
    }

    private func find(_ query: MailQuery) async throws -> [UInt32] {
        if isGmail {
            return try await search("CHARSET UTF-8 X-GM-RAW", literal: Data(query.gmail.utf8))
        }
        if query.text.isEmpty { return try await search(query.standard.isEmpty ? "ALL" : query.standard) }
        let start = query.standard.isEmpty ? "" : query.standard + " "
        let isASCII = query.text.allSatisfy { $0.isASCII }
        return try await search((isASCII ? "" : "CHARSET UTF-8 ") + start + "TEXT", literal: Data(query.text.utf8))
    }

    /// I messaggi di una conversazione, anche inviati e archiviati. Scarica solo la prima parte di ognuno.
    func conversation(_ thread: MailThread, from folder: MailFolder) async throws -> [FullMessage] {
        try await perform {
            guard self.isGmail else { return try await self.standardConversation(thread) }
            let path = try self.conversationPath(from: folder)
            _ = try await self.select(path)
            let uids = Array(try await self.search("X-GM-THRID \(thread.id)").suffix(30))
            if uids.isEmpty { return [] }
            return try await self.messages(uids, path: path, bytes: IMAPClient.firstBytes)
        }
    }

    /// Senza le conversazioni di Gmail: i messaggi dell'elenco, più le proprie risposte fra gli inviati.
    private func standardConversation(_ thread: MailThread) async throws -> [FullMessage] {
        var result: [FullMessage] = []
        for (path, headers) in Dictionary(grouping: thread.messages.suffix(30), by: { $0.mailbox }) {
            _ = try await select(path)
            result += try await messages(headers.map { $0.uid }, path: path, bytes: IMAPClient.firstBytes)
        }
        if thread.id.hasPrefix("<"), let sent = paths[.sent] {
            do {
                _ = try await select(sent)
                let id = IMAPClient.quote(thread.id)
                let uids = Array(try await search("OR HEADER REFERENCES \(id) HEADER IN-REPLY-TO \(id)").suffix(30))
                if !uids.isEmpty { result += try await messages(uids, path: sent, bytes: IMAPClient.firstBytes) }
            } catch MailError.server(_) {
                // Alcuni server non cercano nelle intestazioni: resta ciò che c'è già.
            }
        }
        var seen = Set<String>()
        return result
            .sorted { $0.header.date < $1.header.date }
            .filter { seen.insert($0.header.gmailID).inserted }
    }

    /// Completa un messaggio scaricato in parte.
    func complete(_ message: FullMessage) async throws -> FullMessage {
        try await perform {
            let path = message.header.mailbox
            _ = try await self.select(path)
            let found = try await self.messages([message.header.uid], path: path, bytes: IMAPClient.maximumBytes)
            var result = found.first ?? message
            result.isPartial = false
            return result
        }
    }

    private func messages(_ uids: [UInt32], path: String, bytes: Int) async throws -> [FullMessage] {
        let responses = try await run(
            "UID FETCH \(IMAPClient.set(uids)) (UID FLAGS \(gmailFields)INTERNALDATE BODY.PEEK[]<0.\(bytes)>)"
        )
        var result: [FullMessage] = []
        for response in responses {
            // Una notifica di soli contrassegni può arrivare in mezzo: non ha testo.
            if let item = IMAPClient.message(from: response, path: path), !item.raw.isEmpty {
                result.append(FullMessage(
                    header: item.header, body: MIMEParser.body(of: item.raw), isPartial: item.raw.count >= bytes
                ))
            }
        }
        return result.sorted { $0.header.date < $1.header.date }
    }

    func markConversationRead(_ headers: [MailHeader]) async throws {
        try await perform {
            for (path, items) in Dictionary(grouping: headers, by: { $0.mailbox }) {
                try await self.store(items.map { $0.uid }, path: path, change: "+FLAGS.SILENT (\\Seen)")
            }
        }
    }

    func setFlag(_ flag: String, on: Bool, uids: [UInt32], in folder: MailFolder) async throws {
        try await perform {
            let sign = on ? "+" : "-"
            try await self.store(uids, path: try self.path(for: folder), change: "\(sign)FLAGS.SILENT (\(flag))")
        }
    }

    func move(_ uids: [UInt32], from source: MailFolder, to target: MailFolder) async throws {
        if uids.isEmpty { return }
        try await perform {
            let targetPath = try await self.targetPath(for: target)
            _ = try await self.select(try self.path(for: source))
            try await self.transfer(uids, to: targetPath)
        }
    }

    /// Annulla uno spostamento: ritrova i messaggi con il loro identificativo e li riporta indietro.
    func restore(_ ids: [String], from current: MailFolder, to original: MailFolder) async throws {
        try await perform {
            let target = try self.path(for: original)
            _ = try await self.select(try self.path(for: current))
            var uids: [UInt32] = []
            for id in ids {
                uids += try await self.search(
                    self.isGmail ? "X-GM-MSGID \(id)" : "HEADER MESSAGE-ID \(IMAPClient.quote(id))"
                )
            }
            if !uids.isEmpty { try await self.transfer(uids, to: target) }
        }
    }

    /// Sposta dalla cartella aperta. I server più vecchi non hanno MOVE: si copia e poi si toglie l'originale.
    private func transfer(_ uids: [UInt32], to path: String) async throws {
        let set = IMAPClient.set(uids)
        if canMove {
            _ = try await run("UID MOVE \(set) \(IMAPClient.quote(path))")
            return
        }
        _ = try await run("UID COPY \(set) \(IMAPClient.quote(path))")
        _ = try await run("UID STORE \(set) +FLAGS.SILENT (\\Deleted)")
        _ = try await run(canExpungeByUID ? "UID EXPUNGE \(set)" : "EXPUNGE")
    }

    /// Molti servizi non hanno un archivio finché qualcuno non lo crea.
    private func targetPath(for folder: MailFolder) async throws -> String {
        if folder == .all, !isGmail, paths[.all] == nil {
            _ = try await run("CREATE \"Archivio\"")
            paths[.all] = "Archivio"
        }
        return try path(for: folder)
    }

    func addLabel(_ label: MailFolder, to uids: [UInt32], in folder: MailFolder) async throws {
        try await perform {
            let name = IMAPClient.quote(try self.path(for: label))
            try await self.store(uids, path: try self.path(for: folder), change: "+X-GM-LABELS (\(name))")
        }
    }

    /// Scarica il messaggio intero e ne estrae un allegato.
    func attachment(_ index: Int, of header: MailHeader) async throws -> Data {
        try await perform {
            _ = try await self.select(header.mailbox)
            for response in try await self.run("UID FETCH \(header.uid) (UID BODY.PEEK[])") {
                if let item = IMAPClient.message(from: response, path: ""),
                   let data = MIMEParser.attachment(index, of: item.raw) {
                    return data
                }
            }
            throw MailError.server("allegato non trovato")
        }
    }

    /// Le etichette personali e quanti messaggi da leggere ci sono in ogni cartella.
    func overview() async throws -> (labels: [MailFolder], unread: [MailFolder: Int]) {
        try await perform {
            var unread: [MailFolder: Int] = [:]
            let folders: [MailFolder] = [.inbox, .important, .drafts, .spam] + self.labels.prefix(25)
            for folder in folders {
                guard let path = try? self.path(for: folder) else { continue }
                // Delle bozze interessa quante sono, non quante sono da leggere.
                let item = folder == .drafts ? "MESSAGES" : "UNSEEN"
                for response in try await self.run("STATUS \(IMAPClient.quote(path)) (\(item))") {
                    if response.count >= 4, response[1].text.uppercased() == "STATUS" {
                        unread[folder] = response[3].items.last.flatMap { Int($0.text) } ?? 0
                    }
                }
            }
            return (self.labels, unread)
        }
    }

    /// Quante email da leggere ci sono in ogni categoria di Gmail.
    func unreadByCategory() async throws -> [MailCategory: Int] {
        guard isGmail else { return [:] }
        return try await perform {
            var result: [MailCategory: Int] = [:]
            for category in MailCategory.main + [.purchases] {
                _ = try await self.select(try self.path(for: category.folder))
                result[category] = try await self.find(MailQuery(category: category, filters: [.unread])).count
            }
            return result
        }
    }

    /// Conserva una copia fra gli inviati. Un solo tentativo: ripetere potrebbe crearne due.
    func saveSentCopy(_ raw: Data) async throws {
        try await perform(attempts: 1) {
            let path = try self.path(for: .sent)
            self.socket?.timeout = 120
            defer { self.socket?.timeout = 20 }
            _ = try await self.run("APPEND \(IMAPClient.quote(path)) (\\Seen)", literal: raw)
        }
    }

    // MARK: Connessione

    /// Esegue un'operazione in esclusiva. Se la connessione cade la riapre, fino a tre tentativi.
    private func perform<T>(attempts: Int = 3, _ body: () async throws -> T) async throws -> T {
        await acquire()
        defer { release() }
        if socket != nil, Date().timeIntervalSince(lastUsed) > 90 {
            disconnect()
        }
        var attempt = 1
        while true {
            do {
                try await connectIfNeeded()
                let result = try await body()
                lastUsed = Date()
                return result
            } catch MailError.network {
                disconnect()
                if attempt >= attempts || Task.isCancelled { throw MailError.network }
            }
            // Un istante di attesa: spesso la rete sta solo passando da Wi-Fi a cellulare.
            try? await Task.sleep(nanoseconds: attempt == 1 ? 300_000_000 : 1_500_000_000)
            attempt += 1
        }
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    private func connectIfNeeded() async throws {
        if socket != nil { return }
        let fresh = MailSocket(host: account.server.imapHost, port: account.server.imapPort)
        try await fresh.open()
        _ = try await fresh.readLine()
        socket = fresh
        do {
            _ = try await run("LOGIN \(IMAPClient.quote(account.email)) \(IMAPClient.quote(account.password))")
        } catch MailError.server(_) {
            disconnect()
            throw MailError.auth
        }
        do {
            paths = [.inbox: "INBOX"]
            labels = []
            let features = try await run("CAPABILITY").flatMap { $0 }.map { $0.text.uppercased() }
            canMove = features.contains("MOVE")
            canExpungeByUID = features.contains("UIDPLUS")
            var others: [(name: String, path: String)] = []
            for response in try await run("LIST \"\" \"*\"") {
                guard response.count >= 5, response[1].text.uppercased() == "LIST" else { continue }
                let attributes = response[2].items.map { $0.text.lowercased() }
                let path = response[4].text
                if let folder = MailFolder.system.first(where: { folder in
                    if folder == .all, attributes.contains("\\archive") { return true }
                    return folder.attribute.map { attributes.contains($0) } ?? false
                }) {
                    paths[folder] = path
                } else if path.uppercased() != "INBOX", !attributes.contains("\\noselect") {
                    let separator = response[3].text
                    let name = separator.isEmpty || separator == "NIL" || isGmail
                        ? path : path.components(separatedBy: separator).last ?? path
                    others.append((IMAPClient.decodeName(name), path))
                }
            }
            for item in others {
                // Non tutti i server dicono a che cosa serve una cartella: allora lo dice il nome.
                if !isGmail, let folder = IMAPClient.folder(named: item.name), paths[folder] == nil {
                    paths[folder] = item.path
                } else {
                    labels.append(.label(name: item.name, path: item.path))
                }
            }
        } catch {
            disconnect()
            throw error
        }
    }

    private static func folder(named name: String) -> MailFolder? {
        switch name.lowercased() {
        case "sent", "sent items", "sent messages", "inviati", "inviata", "posta inviata", "outbox": return .sent
        case "drafts", "draft", "bozze": return .drafts
        case "trash", "cestino", "deleted", "deleted items", "deleted messages", "posta eliminata": return .trash
        case "spam", "junk", "junk e-mail", "bulk mail", "bulk", "posta indesiderata": return .spam
        case "archive", "archivio": return .all
        default: return nil
        }
    }

    private func path(for folder: MailFolder) throws -> String {
        if case .label(_, let path) = folder { return path }
        guard let path = paths[folder] else {
            throw MailError.server(
                isGmail
                    ? "la cartella \(folder.title) non è visibile. Attivala in Gmail: Impostazioni, Etichette, Mostra in IMAP."
                    : "la cartella \(folder.title) non esiste in questa casella."
            )
        }
        return path
    }

    private func conversationPath(from folder: MailFolder) throws -> String {
        // Spam e cestino non fanno parte di "Tutti i messaggi".
        if folder != .spam, folder != .trash, let all = paths[.all] { return all }
        return try path(for: folder)
    }

    // MARK: Comandi

    /// Apre una cartella e restituisce quanti messaggi contiene.
    private func select(_ path: String) async throws -> Int {
        var total = 0
        for response in try await run("SELECT \(IMAPClient.quote(path))") {
            if response.count >= 3, response[2].text.uppercased() == "EXISTS" {
                total = Int(response[1].text) ?? 0
            }
        }
        return total
    }

    private func search(_ criteria: String, literal: Data? = nil) async throws -> [UInt32] {
        var found: [UInt32] = []
        for response in try await run("UID SEARCH \(criteria)", literal: literal) {
            if response.count >= 2, response[1].text.uppercased() == "SEARCH" {
                found += response.dropFirst(2).compactMap { UInt32($0.text) }
            }
        }
        return found.sorted()
    }

    private func store(_ uids: [UInt32], path: String, change: String) async throws {
        if uids.isEmpty { return }
        _ = try await select(path)
        _ = try await run("UID STORE \(IMAPClient.set(uids)) \(change)")
    }

    /// Manda un comando e raccoglie le risposte fino a quella con la stessa etichetta.
    private func run(_ command: String, literal: Data? = nil) async throws -> [[IMAPValue]] {
        guard let socket = socket else { throw MailError.network }
        tagNumber += 1
        let tag = "L\(tagNumber)"
        if let literal = literal {
            try await socket.send("\(tag) \(command) {\(literal.count)}\r\n")
        } else {
            try await socket.send("\(tag) \(command)\r\n")
        }
        var responses: [[IMAPValue]] = []
        while true {
            let raw = try await readResponse(socket)
            if raw.first == 43 { // +
                if let literal = literal {
                    try await socket.send(literal + Data("\r\n".utf8))
                } else {
                    try await socket.send("\r\n")
                }
                continue
            }
            if raw.starts(with: Data("\(tag) ".utf8)) {
                let line = String(decoding: raw, as: UTF8.self).dropFirst(tag.count + 1)
                if line.uppercased().hasPrefix("OK") { return responses }
                throw MailError.server(String(line))
            }
            if raw.starts(with: Data("* BYE".utf8)) { throw MailError.network }
            responses.append(IMAPParser.parse(raw))
        }
    }

    /// Una risposta intera: una riga, più gli eventuali letterali {n} che contiene.
    private func readResponse(_ socket: MailSocket) async throws -> Data {
        var whole = Data()
        while true {
            let line = try await socket.readLine()
            whole.append(line)
            guard let count = IMAPClient.literalCount(line) else { return whole }
            whole.append(contentsOf: [13, 10])
            whole.append(try await socket.read(count: count))
        }
    }

    private static func literalCount(_ line: Data) -> Int? {
        guard line.last == 125, let open = line.lastIndex(of: 123) else { return nil }
        let digits = line[line.index(after: open)..<line.index(before: line.endIndex)]
        return Int(String(decoding: digits, as: UTF8.self))
    }

    /// Senza a capo, che chiuderebbero il comando e ne aprirebbero un altro.
    private static func quote(_ text: String) -> String {
        let safe = String(String.UnicodeScalarView(text.unicodeScalars.filter { ![0, 10, 13].contains($0.value) }))
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(safe)\""
    }

    /// I nomi delle cartelle usano una variante di UTF-7: "Citt&AOA-" è "Città".
    private static func decodeName(_ path: String) -> String {
        var output = ""
        var rest = Substring(path)
        while let start = rest.firstIndex(of: "&") {
            output += rest[rest.startIndex..<start]
            let after = rest[rest.index(after: start)...]
            guard let end = after.firstIndex(of: "-") else { return output + rest[start...] }
            var code = after[after.startIndex..<end].replacingOccurrences(of: ",", with: "/")
            if code.isEmpty {
                output += "&"
            } else {
                while code.count % 4 != 0 { code += "=" }
                let data = Data(base64Encoded: code) ?? Data()
                output += String(data: data, encoding: .utf16BigEndian) ?? ""
            }
            rest = after[after.index(after: end)...]
        }
        return output + rest
    }

    private static func set(_ uids: [UInt32]) -> String {
        uids.map { String($0) }.joined(separator: ",")
    }

    /// Legge una risposta "* n FETCH (...)".
    private static func message(from response: [IMAPValue], path: String) -> (header: MailHeader, raw: Data)? {
        guard response.count >= 4, response[2].text.uppercased() == "FETCH" else { return nil }
        let fields = response[3].items
        var uid: UInt32?
        var thread = ""
        var gmailID = ""
        var start = Data()
        var flags: [String] = []
        var date = Date.distantPast
        var raw = Data()
        var index = 0
        while index + 1 < fields.count {
            let key = fields[index].text.uppercased()
            let value = fields[index + 1]
            if key == "UID" {
                uid = UInt32(value.text)
            } else if key == "X-GM-THRID" {
                thread = value.text
            } else if key == "X-GM-MSGID" {
                gmailID = value.text
            } else if key.hasPrefix("BODY[TEXT") {
                start = value.data ?? Data()
            } else if key == "FLAGS" {
                flags = value.items.map { $0.text.lowercased() }
            } else if key == "INTERNALDATE" {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = "d-MMM-yyyy HH:mm:ss Z"
                date = formatter.date(from: value.text.trimmed) ?? date
            } else if key.hasPrefix("BODY[") {
                raw = value.data ?? Data()
            }
            index += 2
        }
        guard let number = uid else { return nil }
        let headers = MIMEParser.split(raw).headers
        let id = "\(path)/\(number)"
        let messageID = (headers["message-id"] ?? "").trimmed
        // Senza Gmail la conversazione si riconosce dal primo messaggio a cui tutti rispondono.
        let root = ((headers["references"] ?? "") + " " + (headers["in-reply-to"] ?? ""))
            .components(separatedBy: .whitespaces)
            .first { $0.hasPrefix("<") && $0.hasSuffix(">") } ?? (messageID.isEmpty ? id : messageID)
        let links = (headers["list-unsubscribe"] ?? "")
            .components(separatedBy: CharacterSet(charactersIn: "<>, "))
            .filter { $0.lowercased().hasPrefix("https://") || $0.lowercased().hasPrefix("mailto:") }
        let link = links.first { $0.lowercased().hasPrefix("https://") } ?? links.first
        let header = MailHeader(
            id: id,
            uid: number,
            threadID: thread.isEmpty ? root : thread,
            gmailID: gmailID.isEmpty ? (messageID.isEmpty ? id : messageID) : gmailID,
            messageID: messageID,
            references: (headers["references"] ?? "").trimmed,
            from: MIMEParser.addresses(headers["from"] ?? "").first ?? MailAddress(name: "Sconosciuto", email: ""),
            replyTo: MIMEParser.addresses(headers["reply-to"] ?? "").first,
            to: MIMEParser.addresses(headers["to"] ?? ""),
            cc: MIMEParser.addresses(headers["cc"] ?? ""),
            subject: MIMEParser.decodeWords(headers["subject"] ?? "").trimmed,
            date: date,
            isRead: flags.contains("\\seen"),
            isFlagged: flags.contains("\\flagged"),
            isBulk: headers["list-unsubscribe"] != nil,
            unsubscribe: link.flatMap { URL(string: $0) },
            hasAttachments: (headers["content-type"] ?? "").lowercased().hasPrefix("multipart/mixed"),
            preview: start.isEmpty ? "" : MIMEParser.preview(of: raw + start)
        )
        return (header, raw)
    }
}
