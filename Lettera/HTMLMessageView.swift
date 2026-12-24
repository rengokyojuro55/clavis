import SwiftUI
import WebKit

/// Le immagini che l'email scarica da Internet. Chi installa Clavis le vede quando tocca il pulsante,
/// perché possono dire al mittente che il messaggio è stato aperto.
enum RemoteImages {
    static let key = "loadImages"

    /// Fino alla 22 si caricavano sempre: chi usava già Clavis continua a vederle.
    static func keepChoice(hasAccounts: Bool) {
        if hasAccounts, UserDefaults.standard.object(forKey: key) == nil {
            UserDefaults.standard.set(true, forKey: key)
        }
    }

    static func isIn(_ html: String) -> Bool {
        let pattern = #"(?:\b(?:src|srcset|background)\s*=|url\()\s*(?:["']|&quot;|&#39;)?\s*https?:"#
        return html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}

/// Mostra l'HTML di un'email. Le immagini già dentro l'email si vedono sempre.
struct HTMLMessageView: View {
    @AppStorage(RemoteImages.key) private var alwaysLoad = false
    @State private var loadOnce = false

    let html: String

    private var allowsImages: Bool { alwaysLoad || loadOnce }

    var body: some View {
        VStack(spacing: 0) {
            if !allowsImages, RemoteImages.isIn(html) {
                Button("Carica le immagini") {
                    loadOnce = true
                }
                .font(.subheadline)
                .padding(8)
            }
            MailWebView(html: html, allowsImages: allowsImages)
        }
    }
}

struct MailWebView: UIViewRepresentable {
    let html: String
    let allowsImages: Bool

    final class Coordinator: NSObject, WKNavigationDelegate {
        var loaded: String?

        @MainActor
        func webView(
            _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else { return .cancel }
            let scheme = (url.scheme ?? "").lowercased()
            if navigationAction.navigationType == .linkActivated {
                if ["http", "https", "mailto", "tel"].contains(scheme) {
                    LinkOpener.open(url)
                }
                return .cancel
            }
            return scheme == "about" ? .allow : .cancel
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        let sources = allowsImages ? "data: https:" : "data:"
        let page = """
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src \(sources); style-src 'unsafe-inline'; upgrade-insecure-requests">
        <meta name="viewport" content="width=device-width">
        <style>body { font: -apple-system-body; overflow-wrap: break-word; } img { max-width: 100% !important; height: auto !important; }</style>
        \(html)
        """
        if context.coordinator.loaded == page { return }
        context.coordinator.loaded = page
        view.loadHTMLString(page, baseURL: nil)
    }
}
