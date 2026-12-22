import SafariServices
import SwiftUI

/// Apre i link in una pagina dentro Clavis, sopra qualunque schermata.
@MainActor
enum LinkOpener {
    static func open(_ url: URL) {
        let scheme = (url.scheme ?? "").lowercased()
        guard scheme == "http" || scheme == "https" else {
            if scheme == "mailto" || scheme == "tel" { UIApplication.shared.open(url) }
            return
        }
        let scene = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else {
            UIApplication.shared.open(url)
            return
        }
        while let next = top.presentedViewController { top = next }
        top.present(SFSafariViewController(url: url), animated: true)
    }

    static var action: OpenURLAction {
        OpenURLAction { url in
            open(url)
            return .handled
        }
    }
}

struct MailLink: Identifiable, Hashable {
    var title: String
    var url: URL
    var id: String { url.absoluteString }
    var host: String { url.host() ?? url.absoluteString }
}

enum LinkFinder {
    /// Il testo con i link toccabili. Quelli lunghissimi mostrano solo il sito.
    static func attributed(_ text: String) -> AttributedString {
        guard text.count < 60_000, text.contains("."),
              let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return AttributedString(text) }
        let source = text as NSString
        var output = AttributedString()
        var cursor = 0
        for match in detector.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            guard let url = match.url else { continue }
            output += AttributedString(
                source.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            )
            let shown = source.substring(with: match.range)
            var piece = AttributedString(shown.count > 45 ? (url.host() ?? "link") + "/…" : shown)
            piece.link = url
            piece.swiftUI.underlineStyle = Text.LineStyle.single
            output += piece
            cursor = match.range.location + match.range.length
        }
        output += AttributedString(source.substring(from: cursor))
        return output
    }

    /// Tutti i link di un'email, con il testo su cui stanno.
    static func links(in body: MailBody) async -> [MailLink] {
        var result: [MailLink] = []
        var seen = Set<String>()
        func add(_ title: String, _ address: String) {
            guard let url = URL(string: address), url.scheme == "https" || url.scheme == "http",
                  seen.insert(address).inserted
            else { return }
            let clean = title.replacingOccurrences(of: "\n", with: " ").trimmed
            result.append(MailLink(title: clean.isEmpty ? (url.host() ?? address) : clean, url: url))
        }
        if let html = body.html,
           let regex = try? NSRegularExpression(
               pattern: "(?is)<a\\b[^>]*?href\\s*=\\s*[\"']([^\"']+)[\"'][^>]*>(.*?)</a>"
           ) {
            let source = html as NSString
            for match in regex.matches(in: html, range: NSRange(location: 0, length: source.length)).prefix(150) {
                add(
                    MIMEParser.plainText(fromHTML: source.substring(with: match.range(at: 2))),
                    MIMEParser.plainText(fromHTML: source.substring(with: match.range(at: 1)))
                )
            }
        } else if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let source = body.text as NSString
            for match in detector.matches(in: body.text, range: NSRange(location: 0, length: source.length)) {
                if let url = match.url { add("", url.absoluteString) }
            }
        }
        return Array(result.prefix(60))
    }
}

/// L'elenco dei link di un'email, con il sito vero a cui portano.
struct LinkList: View {
    @State private var links: [MailLink] = []
    @State private var isOpen: Bool

    let message: FullMessage
    private let startsOpen: Bool

    init(message: FullMessage, startsOpen: Bool = false) {
        self.message = message
        self.startsOpen = startsOpen
        _isOpen = State(initialValue: startsOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !links.isEmpty {
                Button {
                    withAnimation { isOpen.toggle() }
                } label: {
                    HStack {
                        Label(links.count == 1 ? "1 link" : "\(links.count) link", systemImage: "link")
                        Spacer(minLength: 8)
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .contentShape(Rectangle())
                }
                if isOpen {
                    if links.count > 5, !startsOpen {
                        ScrollView { rows }.frame(maxHeight: 260)
                    } else {
                        rows
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .task(id: message) { links = await LinkFinder.links(in: message.body) }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(links) { link in
                Divider()
                Button {
                    LinkOpener.open(link.url)
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(link.title).font(.subheadline).lineLimit(2)
                        Text(link.host).font(.caption).foregroundStyle(.tint).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .contentShape(Rectangle())
                }
                .contextMenu {
                    Button {
                        UIPasteboard.general.url = link.url
                    } label: {
                        Label("Copia link", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }
}
