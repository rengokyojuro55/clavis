import Foundation

/// Trasforma un messaggio grezzo in testo, HTML e nomi degli allegati.
enum MIMEParser {
    // MARK: Struttura

    static func body(of raw: Data) -> MailBody {
        var result = MailBody()
        var images: [String: String] = [:]
        var unused: Data?
        collect(raw, depth: 0, into: &result, images: &images, wanted: nil, found: &unused)
        if var html = result.html {
            for (contentID, uri) in images {
                html = html.replacingOccurrences(of: "cid:" + contentID, with: uri)
            }
            result.html = html
            if result.text.trimmed.isEmpty {
                result.text = plainText(fromHTML: html)
            }
        }
        result.text = result.text.trimmed
        return result
    }

    /// Il contenuto di un allegato, dato il messaggio intero.
    static func attachment(_ index: Int, of raw: Data) -> Data? {
        var result = MailBody()
        var images: [String: String] = [:]
        var found: Data?
        collect(raw, depth: 0, into: &result, images: &images, wanted: index, found: &found)
        return found
    }

    /// Una riga di anteprima. Il messaggio può essere tagliato a metà.
    static func preview(of raw: Data) -> String {
        let text = withoutQuote(body(of: raw).text)
            .replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[\\s\\u00A0\\u200B\\u200C\\u034F\\u00AD]+", with: " ", options: .regularExpression)
        return String(text.trimmed.prefix(160))
    }

    static func split(_ raw: Data) -> (headers: [String: String], body: Data) {
        // Una parte può non avere intestazioni: comincia subito con la riga vuota.
        if raw.first == 10 { return ([:], Data(raw.dropFirst())) }
        if raw.starts(with: [13, 10]) { return ([:], Data(raw.dropFirst(2))) }
        var headerData = raw
        var body = Data()
        let crlf = raw.range(of: Data([13, 10, 13, 10]))
        let lf = raw.range(of: Data([10, 10]))
        var end = crlf ?? lf
        if let first = crlf, let second = lf, second.lowerBound < first.lowerBound { end = second }
        if let end = end {
            headerData = Data(raw[raw.startIndex..<end.lowerBound])
            body = Data(raw[end.upperBound...])
        }
        let text = (String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1) ?? "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix(" ") || line.hasPrefix("\t"), !lines.isEmpty {
                lines[lines.count - 1] += " " + line.trimmed
            } else {
                lines.append(line)
            }
        }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[line.startIndex..<colon]).trimmed.lowercased()
            if headers[key] == nil {
                headers[key] = String(line[line.index(after: colon)...]).trimmed
            }
        }
        return (headers, body)
    }

    private static func collect(
        _ raw: Data, depth: Int, into result: inout MailBody, images: inout [String: String],
        wanted: Int?, found: inout Data?
    ) {
        if depth > 12 { return }
        let part = split(raw)
        let type = parameters(part.headers["content-type"] ?? "text/plain")
        let disposition = parameters(part.headers["content-disposition"] ?? "")
        let kind = type.value.isEmpty ? "text/plain" : type.value

        if kind.hasPrefix("multipart/"), let boundary = type.parameters["boundary"], !boundary.isEmpty {
            for section in sections(part.body, boundary: boundary) {
                collect(section, depth: depth + 1, into: &result, images: &images, wanted: wanted, found: &found)
            }
            return
        }

        let name = decodeWords(disposition.parameters["filename"] ?? type.parameters["name"] ?? "")
        let isAttachment = disposition.value == "attachment"
        if !isAttachment, kind == "text/plain" || kind == "text/html" {
            let data = decodeTransfer(part.body, part.headers["content-transfer-encoding"] ?? "")
            let text = string(data, charset: type.parameters["charset"] ?? "utf-8")
                .replacingOccurrences(of: "\r\n", with: "\n")
            if kind == "text/html" {
                result.html = (result.html ?? "") + text
            } else {
                result.text += (result.text.isEmpty ? "" : "\n") + text
            }
            return
        }

        if kind.hasPrefix("image/"), let contentID = part.headers["content-id"], !isAttachment {
            let data = decodeTransfer(part.body, part.headers["content-transfer-encoding"] ?? "")
            let clean = contentID.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            if data.count < 1_500_000 {
                images[clean] = "data:\(kind);base64," + data.base64EncodedString()
            }
            return
        }
        let index = result.attachments.count
        let transfer = part.headers["content-transfer-encoding"] ?? ""
        if index == wanted {
            found = decodeTransfer(part.body, transfer)
        }
        let isBase64 = transfer.trimmed.lowercased() == "base64"
        result.attachments.append(MailAttachment(
            id: index,
            name: name.isEmpty ? (kind == "message/rfc822" ? "Messaggio.eml" : "Allegato") : name,
            size: isBase64 ? part.body.count * 73 / 100 : part.body.count
        ))
    }

    private static func sections(_ body: Data, boundary: String) -> [Data] {
        let marker = Data(("--" + boundary).utf8)
        var result: [Data] = []
        var start: Int?
        var position = body.startIndex
        while position < body.endIndex, let found = body.range(of: marker, in: position..<body.endIndex) {
            position = found.upperBound
            let atLineStart = found.lowerBound == body.startIndex || body[found.lowerBound - 1] == 10
            let after = found.upperBound < body.endIndex ? body[found.upperBound] : 10
            // Dopo il delimitatore può esserci solo fine riga, spazio o "--".
            let next = found.upperBound + 1 < body.endIndex ? body[found.upperBound + 1] : 10
            let isEnd = after == 45 && next == 45
            let isBreak = after == 13 || after == 10 || after == 32 || after == 9
            if !atLineStart || !(isEnd || isBreak) { continue }
            if let begin = start, begin <= found.lowerBound {
                result.append(Data(body[begin..<found.lowerBound]))
            }
            start = nil
            if isEnd { return result }
            guard let newline = body[found.upperBound...].firstIndex(of: 10) else { return result }
            start = newline + 1
            position = newline + 1
        }
        if let begin = start, begin < body.endIndex {
            result.append(Data(body[begin...])) // messaggio troncato
        }
        return result
    }

    /// "text/plain; charset=utf-8" diventa il valore più i parametri.
    private static func parameters(_ header: String) -> (value: String, parameters: [String: String]) {
        let pieces = splitOutsideQuotes(header, on: ";")
        var result: [String: String] = [:]
        for piece in pieces.dropFirst() {
            guard let equal = piece.firstIndex(of: "=") else { continue }
            var key = String(piece[piece.startIndex..<equal]).trimmed.lowercased()
            var value = String(piece[piece.index(after: equal)...]).trimmed
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if key.hasSuffix("*") {
                key = String(key.dropLast())
                if let quote = value.range(of: "''") {
                    value = String(value[quote.upperBound...])
                }
                value = value.removingPercentEncoding ?? value
            }
            result[key] = value
        }
        return ((pieces.first ?? "").trimmed.lowercased(), result)
    }

    private static func splitOutsideQuotes(_ text: String, on separator: Character) -> [String] {
        var pieces: [String] = []
        var current = ""
        var quoted = false
        for character in text {
            if character == "\"" { quoted.toggle() }
            if character == separator, !quoted {
                pieces.append(current)
                current = ""
            } else {
                current.append(character)
            }
        }
        pieces.append(current)
        return pieces
    }

    // MARK: Codifiche

    private static func decodeTransfer(_ data: Data, _ encoding: String) -> Data {
        switch encoding.trimmed.lowercased() {
        case "base64": return decodeBase64(data)
        case "quoted-printable": return decodeQuoted(data, isHeader: false)
        default: return data
        }
    }

    private static func decodeBase64(_ data: Data) -> Data {
        var clean = Data()
        clean.reserveCapacity(data.count + 2)
        for byte in data {
            switch byte {
            case 65...90, 97...122, 48...57, 43, 47: clean.append(byte)
            default: break
            }
        }
        switch clean.count % 4 {
        case 1: clean.removeLast()
        case 2: clean.append(contentsOf: [61, 61])
        case 3: clean.append(61)
        default: break
        }
        return Data(base64Encoded: clean) ?? Data()
    }

    private static func decodeQuoted(_ data: Data, isHeader: Bool) -> Data {
        let bytes = [UInt8](data)
        var out = Data()
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == 61 {
                if index + 2 < bytes.count, let high = hex(bytes[index + 1]), let low = hex(bytes[index + 2]) {
                    out.append(high * 16 + low)
                    index += 3
                    continue
                }
                // A capo morbido: la riga continua.
                if index + 1 < bytes.count, bytes[index + 1] == 10 {
                    index += 2
                    continue
                }
                if index + 2 < bytes.count, bytes[index + 1] == 13, bytes[index + 2] == 10 {
                    index += 3
                    continue
                }
            }
            out.append(isHeader && byte == 95 ? 32 : byte)
            index += 1
        }
        return out
    }

    private static func hex(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: return byte - 48
        case 65...70: return byte - 55
        case 97...102: return byte - 87
        default: return nil
        }
    }

    private static func string(_ data: Data, charset: String) -> String {
        let name = charset.trimmed.lowercased()
        if name.isEmpty || name == "utf-8" || name == "utf8" || name == "us-ascii" {
            return String(data: data, encoding: .utf8) ?? (name == "us-ascii"
                ? String(data: data, encoding: .isoLatin1) ?? "" : String(decoding: data, as: UTF8.self))
        }
        let encoding = CFStringConvertIANACharSetNameToEncoding(name as CFString)
        if encoding != kCFStringEncodingInvalidId {
            let native = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
            if let text = String(data: data, encoding: native) { return text }
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
    }

    /// Decodifica le parole come "=?UTF-8?Q?Citt=C3=A0?=" nelle intestazioni.
    static func decodeWords(_ text: String) -> String {
        guard text.contains("=?"),
              let regex = try? NSRegularExpression(pattern: "=\\?([^?]+)\\?([bBqQ])\\?([^?]*)\\?=")
        else { return text }
        let source = text as NSString
        var output = ""
        var pending = Data()
        var pendingCharset = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            let gap = source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let charset = source.substring(with: match.range(at: 1)).components(separatedBy: "*")[0].lowercased()
            let continues = !pending.isEmpty && gap.trimmed.isEmpty
            // Un carattere può essere spezzato fra due parole vicine: si uniscono prima i byte.
            if !continues || charset != pendingCharset {
                output += string(pending, charset: pendingCharset)
                pending = Data()
                if !continues { output += gap }
            }
            pendingCharset = charset
            let content = Data(source.substring(with: match.range(at: 3)).utf8)
            let isBase64 = source.substring(with: match.range(at: 2)).lowercased() == "b"
            pending.append(isBase64 ? decodeBase64(content) : decodeQuoted(content, isHeader: true))
            cursor = match.range.location + match.range.length
        }
        output += string(pending, charset: pendingCharset)
        output += source.substring(from: cursor)
        return output
    }

    static func addresses(_ header: String) -> [MailAddress] {
        splitOutsideQuotes(header, on: ",").compactMap { (piece: String) -> MailAddress? in
            let text = piece.trimmed
            if text.isEmpty { return nil }
            if let open = text.lastIndex(of: "<"), let close = text.lastIndex(of: ">"), open < close {
                let email = String(text[text.index(after: open)..<close]).trimmed
                let name = String(text[text.startIndex..<open])
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\" \t"))
                    .replacingOccurrences(of: "\\\"", with: "\"")
                return MailAddress(name: decodeWords(name).trimmed, email: email)
            }
            return text.contains("@") ? MailAddress(name: "", email: text) : nil
        }
    }

    // MARK: Testo

    static func plainText(fromHTML html: String) -> String {
        func replace(_ text: String, _ pattern: String, _ value: String) -> String {
            text.replacingOccurrences(of: pattern, with: value, options: .regularExpression)
        }
        var text = replace(html, "(?is)<(head|style|script|title)\\b.*?</\\1>", "")
        text = replace(text, "(?is)<(head|style|script|title)\\b.*$", "") // rimasto aperto: testo tagliato
        text = replace(text, "(?s)<!--.*?-->", "")
        text = replace(text, "\\s+", " ")
        text = replace(text, "(?i)<br\\s*/?>|</(p|div|tr|li|h[1-6]|blockquote)>", "\n")
        text = replace(text, "<[^>]*(>|$)", "")
        text = decodeEntities(text)
        text = replace(text, "[ \\t\\u00A0\\u200B\\u200C\\u034F]+", " ")
        text = replace(text, " ?\\n ?", "\n")
        text = replace(text, "\\n{3,}", "\n\n")
        return text.trimmed
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&"),
              let regex = try? NSRegularExpression(pattern: "&(#[0-9]+|#[xX][0-9a-fA-F]+|[a-zA-Z]+);")
        else { return text }
        let named: [String: String] = [
            "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
            "agrave": "à", "egrave": "è", "eacute": "é", "igrave": "ì", "ograve": "ò", "ugrave": "ù",
            "Egrave": "È", "Agrave": "À", "euro": "€", "copy": "©", "reg": "®", "trade": "™",
            "rsquo": "’", "lsquo": "‘", "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»",
            "ndash": "–", "mdash": "—", "hellip": "…", "bull": "•", "middot": "·", "zwnj": "", "shy": "",
        ]
        let source = text as NSString
        var output = ""
        var cursor = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            output += source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let name = source.substring(with: match.range(at: 1))
            var value: String?
            if name.hasPrefix("#x") || name.hasPrefix("#X") {
                value = UInt32(name.dropFirst(2), radix: 16).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else if name.hasPrefix("#") {
                value = UInt32(name.dropFirst()).flatMap { Unicode.Scalar($0) }.map { String(Character($0)) }
            } else {
                value = named[name]
            }
            output += value ?? source.substring(with: match.range)
            cursor = match.range.location + match.range.length
        }
        return output + source.substring(from: cursor)
    }

    /// Il testo senza la citazione del messaggio precedente.
    static func withoutQuote(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        var end = lines.count
        for index in lines.indices {
            let line = lines[index].trimmed
            let next = index + 1 < lines.count ? lines[index + 1].trimmed : ""
            let isIntro = line.hasPrefix("Il ") || line.hasPrefix("On ")
            let closes = [line, line + " " + next].contains {
                $0.hasSuffix("ha scritto:") || $0.hasSuffix("wrote:")
            }
            if (isIntro && closes) || line.hasPrefix("-----Original Message") || line.hasPrefix("-----Messaggio originale") {
                end = index
                break
            }
        }
        let kept = lines[0..<end].joined(separator: "\n").trimmed
        return kept.isEmpty ? text : kept
    }
}
