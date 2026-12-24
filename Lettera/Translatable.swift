import Foundation

/// Un testo o una pagina divisi in pezzi: si traducono solo le parole, il resto torna identico al suo posto.
struct Translatable {
    /// Una frase da tradurre e i punti in cui compare.
    struct Phrase {
        var text: String
        var places: [Int]
    }

    private(set) var phrases: [Phrase] = []
    private var pieces: [String] = []
    private var isHTML = false

    var result: String { pieces.joined() }

    /// Testo semplice: una frase per riga.
    init(text: String) {
        // I link lunghissimi rallentano e non si traducono: restano nel testo originale.
        let clean = text.replacingOccurrences(of: "https?://\\S{40,}", with: "[link]", options: .regularExpression)
        for (index, line) in clean.components(separatedBy: "\n").enumerated() {
            if index > 0 { pieces.append("\n") }
            add(line)
        }
        merge()
    }

    /// Pagina HTML: tag, immagini, stili e link non si toccano.
    init(html: String) {
        isHTML = true
        let units = Array(html.utf16)
        func piece(_ start: Int, _ end: Int) -> String { String(decoding: units[start..<end], as: UTF16.self) }
        var textStart = 0
        var index = 0
        while let open = HTMLScanner.find("<", in: units, from: index) {
            guard HTMLScanner.isMarkup(units, at: open) else {
                index = open + 1
                continue
            }
            let end = HTMLScanner.end(ofMarkupAt: open, in: units)
            if open > textStart { add(piece(textStart, open)) }
            pieces.append(piece(open, end))
            textStart = end
            index = end
        }
        if textStart < units.count { add(piece(textStart, units.count)) }
        merge()
    }

    mutating func replace(_ index: Int, with translation: String) {
        guard phrases.indices.contains(index) else { return }
        let safe = isHTML
            ? translation
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            : translation
        for place in phrases[index].places { pieces[place] = safe }
    }

    /// Separa gli spazi ai lati, che in una pagina contano per l'impaginazione.
    private mutating func add(_ raw: String) {
        if raw.isEmpty { return }
        let readable = isHTML ? MIMEParser.decodeEntities(raw) : raw
        let core = readable.trimmed
        let words = core.replacingOccurrences(of: "https?://\\S+|\\S+@\\S+|\\[link\\]", with: "", options: .regularExpression)
        guard words.contains(where: { $0.isLetter }) else {
            pieces.append(raw)
            return
        }
        if readable.first?.isWhitespace == true { pieces.append(" ") }
        // A capo e rientri del codice non fanno parte della frase.
        let phrase = isHTML
            ? core.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) : core
        phrases.append(Phrase(text: phrase, places: [pieces.count]))
        pieces.append(isHTML ? raw.trimmed : core)
        if readable.last?.isWhitespace == true { pieces.append(" ") }
    }

    /// Le frasi ripetute si traducono una volta sola.
    private mutating func merge() {
        var positions: [String: Int] = [:]
        var unique: [Phrase] = []
        for phrase in phrases {
            if let index = positions[phrase.text] {
                unique[index].places += phrase.places
            } else {
                positions[phrase.text] = unique.count
                unique.append(phrase)
            }
        }
        phrases = unique
    }
}

/// Trova dove finisce ogni tag come fa un browser: un ">" dentro le virgolette, per esempio
/// nella descrizione di un'immagine, non chiude il tag.
enum HTMLScanner {
    private static let quote = UInt16(34), apostrophe = UInt16(39), equals = UInt16(61), close = UInt16(62)

    static func find(_ text: String, in units: [UInt16], from start: Int) -> Int? {
        let wanted = Array(text.utf16)
        guard !wanted.isEmpty, units.count >= wanted.count, start <= units.count - wanted.count else { return nil }
        for index in start...(units.count - wanted.count) where units[index] == wanted[0] {
            if wanted.indices.allSatisfy({ units[index + $0] == wanted[$0] }) { return index }
        }
        return nil
    }

    /// Un "<" seguito da altro, come in "3 < 5", è testo.
    static func isMarkup(_ units: [UInt16], at index: Int) -> Bool {
        guard index + 1 < units.count else { return false }
        let next = units[index + 1]
        return isLetter(next) || next == 47 || next == 33 || next == 63 // "/", "!", "?"
    }

    /// La posizione dopo il tag o il commento. Stili, script e titolo contano come un pezzo solo.
    static func end(ofMarkupAt start: Int, in units: [UInt16]) -> Int {
        if units[start...].starts(with: Array("<!--".utf16)) {
            return find("-->", in: units, from: start + 2).map { $0 + 3 } ?? units.count
        }
        let end = endOfTag(start, units)
        let name = lowercased(units[(start + 1)...].prefix { isLetter($0) })
        guard ["style", "script", "title"].contains(name) else { return end }
        var index = end
        // Se il pezzo non si chiude, perché l'email è tagliata, non è comunque testo da leggere.
        while let found = find("</", in: units, from: index) {
            if lowercased(units[(found + 2)...].prefix { isLetter($0) }) == name { return endOfTag(found, units) }
            index = found + 2
        }
        return units.count
    }

    private static func endOfTag(_ start: Int, _ units: [UInt16]) -> Int {
        var index = start + 1
        var isValue = false
        while index < units.count {
            let unit = units[index]
            if isValue, unit == quote || unit == apostrophe,
               let closing = units[(index + 1)...].firstIndex(of: unit) {
                index = closing + 1
                isValue = false
                continue
            }
            if unit == close { return index + 1 }
            if unit == equals {
                isValue = true
            } else if unit > 32 {
                isValue = false
            }
            index += 1
        }
        return units.count
    }

    private static func isLetter(_ unit: UInt16) -> Bool {
        (65...90).contains(unit) || (97...122).contains(unit)
    }

    private static func lowercased(_ units: ArraySlice<UInt16>) -> String {
        String(decoding: units, as: UTF16.self).lowercased()
    }
}
