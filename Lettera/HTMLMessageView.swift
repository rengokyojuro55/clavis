import SwiftUI
import WebKit

/// Mostra l'HTML di un'email. Le immagini remote si possono bloccare dalle Impostazioni.
struct HTMLMessageView: View {
    @AppStorage("loadImages") private var alwaysLoad = true
    @State private var loadOnce = false

    let html: String

    private var allowsImages: Bool { alwaysLoad || loadOnce }

    var body: some View {
        VStack(spacing: 0) {
            if !allowsImages, html.range(of: "<img", options: .caseInsensitive) != nil {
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
