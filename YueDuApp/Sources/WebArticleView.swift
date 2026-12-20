import SwiftUI
import WebKit

/// Minimal WKWebView wrapper for reading an RSS article's full page -- SwiftUI has no native
/// WebView on this deployment target (iOS 17), so this is the standard UIViewRepresentable bridge.
struct WebArticleView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        WKWebView()
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard webView.url != url else { return }
        webView.load(URLRequest(url: url))
    }
}

/// Shows a ready-made HTML page (a rule-extracted RSS article), relative links resolved against
/// the article's own address.
struct WebArticleHTMLView: UIViewRepresentable {
    let html: String
    let baseURL: URL?

    func makeUIView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.loadHTMLString(html, baseURL: baseURL)
        return view
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
