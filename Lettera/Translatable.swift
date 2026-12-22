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
        let pattern = "(?is)<!--.*?-->|<(style|script|title)\\b.*?</\\1\\s*>|<[^>]*>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            pieces = [html]
            return
        }
        let source = html as NSString
        var cursor = 0
        for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            add(source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            pieces.append(source.substring(with: match.range))
            cursor = match.range.location + match.range.length
        }
        add(source.substring(from: cursor))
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
