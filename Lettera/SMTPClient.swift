import Foundation
import UniformTypeIdentifiers

struct OutgoingFile: Identifiable, Hashable, Codable {
    var id = UUID()
    var name: String
    var data: Data
}

struct OutgoingMail: Codable {
    var recipients: [String]
    var subject: String
    var text: String
    var inReplyTo: String = ""
    var references: String = ""
    var cc: [String] = []
    var files: [OutgoingFile] = []
}

/// Invia i messaggi con il server del proprio account.
enum SMTPClient {
    static func recipients(from text: String) throws -> [String] {
        let pieces = text
            .components(separatedBy: CharacterSet(charactersIn: ",;\n"))
            .map { $0.trimmed }
            .filter { !$0.isEmpty }
        for piece in pieces {
            let valid = piece.range(
                of: "^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+\\.[A-Za-z0-9-]+$",
                options: .regularExpression
            ) != nil
            if !valid { throw MailError.badAddress(piece) }
        }
        if pieces.isEmpty { throw MailError.badAddress("manca il destinatario") }
        return pieces
    }

    /// Controlla che il server di uscita accetti la password, senza spedire nulla.
    static func verify(_ account: SavedAccount) async throws {
        let socket = try await connect(account)
        try? await socket.send("QUIT\r\n")
        socket.close()
    }

    /// Spedisce e restituisce il messaggio completo, da conservare fra gli inviati.
    static func send(_ mail: OutgoingMail, account: SavedAccount) async throws -> Data {
        let raw = Data(message(mail, email: account.email).utf8)
        let socket = try await connect(account)
        defer { socket.close() }
        try await command(socket, "MAIL FROM:<\(account.email)>", 250)
        for recipient in mail.recipients + mail.cc {
            try await command(socket, "RCPT TO:<\(recipient)>", 250)
        }
        try await command(socket, "DATA", 354)
        do {
            socket.timeout = 240 // con allegati grandi la conferma può tardare
            let data = raw + Data("\r\n.\r\n".utf8)
            var offset = 0
            while offset < data.count {
                let end = min(offset + 65536, data.count)
                try await socket.send(data.subdata(in: offset..<end))
                offset = end
            }
            try await expect(socket, 250)
        } catch MailError.network {
            throw MailError.maybeSent
        }
        try? await socket.send("QUIT\r\n")
        return raw
    }

    private static func connect(_ account: SavedAccount) async throws -> any MailTransport {
        let server = account.server
        let socket: any MailTransport = server.usesStartTLS
            ? UpgradingSocket(host: server.smtpHost, port: server.smtpPort)
            : MailSocket(host: server.smtpHost, port: server.smtpPort)
        do {
            try await socket.open()
            try await expect(socket, 220)
            var features = try await command(socket, "EHLO clavis.app", 250)
            if server.usesStartTLS {
                try await command(socket, "STARTTLS", 220)
                try await socket.startTLS()
                features = try await command(socket, "EHLO clavis.app", 250)
            }
            try await logIn(socket, account, features)
            return socket
        } catch {
            socket.close()
            throw error
        }
    }

    private static func logIn(
        _ socket: any MailTransport, _ account: SavedAccount, _ features: [String]
    ) async throws {
        let methods = features.first { $0.uppercased().dropFirst(4).hasPrefix("AUTH") }?.uppercased() ?? "AUTH PLAIN"
        do {
            if methods.contains("PLAIN") || !methods.contains("LOGIN") {
                let secret = Data("\u{0}\(account.email)\u{0}\(account.password)".utf8).base64EncodedString()
                try await command(socket, "AUTH PLAIN \(secret)", 235)
            } else {
                try await command(socket, "AUTH LOGIN", 334)
                try await command(socket, Data(account.email.utf8).base64EncodedString(), 334)
                try await command(socket, Data(account.password.utf8).base64EncodedString(), 235)
            }
        } catch MailError.server(_) {
            throw MailError.auth
        }
    }

    @discardableResult
    private static func command(_ socket: any MailTransport, _ text: String, _ code: Int) async throws -> [String] {
        try await socket.send(text + "\r\n")
        return try await expect(socket, code)
    }

    @discardableResult
    private static func expect(_ socket: any MailTransport, _ code: Int) async throws -> [String] {
        var lines: [String] = []
        while true {
            let line = String(decoding: try await socket.readLine(), as: UTF8.self)
            lines.append(line)
            // "250-" annuncia altre righe, "250 " è l'ultima.
            if line.count > 3, Array(line)[3] == "-" { continue }
            if line.hasPrefix(String(code)) { return lines }
            throw MailError.server(line)
        }
    }

    private static func message(_ mail: OutgoingMail, email: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        let domain = email.components(separatedBy: "@").last ?? "gmail.com"
        var headers = [
            "From: <\(email)>",
            "To: " + mail.recipients.map { "<\($0)>" }.joined(separator: ",\r\n "),
            "Subject: " + encodedHeader(mail.subject),
            "Date: " + formatter.string(from: Date()),
            "Message-ID: <\(UUID().uuidString)@\(domain)>",
            "MIME-Version: 1.0",
        ]
        if !mail.cc.isEmpty {
            headers.append("Cc: " + mail.cc.map { "<\($0)>" }.joined(separator: ",\r\n "))
        }
        if !mail.inReplyTo.isEmpty {
            headers.append("In-Reply-To: " + oneLine(mail.inReplyTo))
            let chain = (oneLine(mail.references) + " " + oneLine(mail.inReplyTo))
                .components(separatedBy: " ")
                .filter { !$0.isEmpty }
            headers.append("References: " + chain.suffix(20).joined(separator: "\r\n "))
        }
        let text = mail.text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n", with: "\r\n")
        let textPart = "Content-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: base64\r\n\r\n"
            + base64Lines(Data(text.utf8))
        if mail.files.isEmpty {
            return headers.joined(separator: "\r\n") + "\r\n" + textPart
        }
        let boundary = "lettera-" + UUID().uuidString
        headers.append("Content-Type: multipart/mixed; boundary=\"\(boundary)\"")
        var output = headers.joined(separator: "\r\n") + "\r\n\r\n--\(boundary)\r\n" + textPart
        for file in mail.files {
            let fileExtension = (file.name as NSString).pathExtension
            let type = UTType(filenameExtension: fileExtension)?.preferredMIMEType ?? "application/octet-stream"
            let name = oneLine(file.name).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "allegato"
            output += "\r\n--\(boundary)\r\nContent-Type: \(type)\r\n"
            output += "Content-Disposition: attachment; filename*=UTF-8''\(name)\r\n"
            output += "Content-Transfer-Encoding: base64\r\n\r\n" + base64Lines(file.data)
        }
        return output + "\r\n--\(boundary)--"
    }

    private static func base64Lines(_ data: Data) -> String {
        data.base64EncodedString(
            options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed]
        )
    }

    private static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmed
    }

    /// L'oggetto in parole codificate brevi, senza spezzare i caratteri.
    private static func encodedHeader(_ text: String) -> String {
        var words: [String] = []
        var chunk = ""
        for character in oneLine(text) {
            if chunk.utf8.count + String(character).utf8.count > 40 {
                words.append(chunk)
                chunk = ""
            }
            chunk.append(character)
        }
        if !chunk.isEmpty { words.append(chunk) }
        return words
            .map { "=?UTF-8?B?" + Data($0.utf8).base64EncodedString() + "?=" }
            .joined(separator: "\r\n ")
    }
}
