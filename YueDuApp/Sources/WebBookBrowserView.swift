import SwiftUI
import WebKit
import BookSourceModel
import WebBookOrchestrator

/// 浏览器找书: a plain in-app browser (search engines + address bar) that recognises novel pages
/// as you browse. On a book's contents page or any of its chapters, "转为书籍" makes a 网页转书
/// source for the site (rules not needed -- `WebBookDetector` reads the pages) and opens the
/// book's detail page, from where it can be shelved and read like any other book.
struct WebBookBrowserView: View {
    /// The browser presents itself as mobile Safari; the 网页转书 source keeps the same UA so
    /// the pages the app later fetches (and any Cloudflare clearance) match what was seen here.
    static let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    @EnvironmentObject private var env: AppEnvironment
    @StateObject private var browser = BookBrowserModel()
    @State private var address = ""
    @State private var engines: [WebSearchEngine] = WebSearchEngine.defaults
    @State private var engineID = WebSearchEngine.defaults.first?.id ?? ""
    @State private var opening: OpenedWebBook?
    @State private var message: String?
    @State private var isConverting = false
    @FocusState private var addressFocused: Bool
    /// Opens straight onto this page -- the search screen's 搜索网页 engines land here.
    var initialURL: URL?
    var initialQuery: String = ""
    var initialEngineID: String?

    init(initialURL: URL? = nil, initialQuery: String = "", initialEngineID: String? = nil) {
        self.initialURL = initialURL
        self.initialQuery = initialQuery
        self.initialEngineID = initialEngineID
        _address = State(initialValue: initialQuery)
        if let initialEngineID { _engineID = State(initialValue: initialEngineID) }
    }

    var body: some View {
        VStack(spacing: 0) {
            addressBar
            if browser.progress < 1 {
                ProgressView(value: browser.progress).progressViewStyle(.linear).frame(height: 2)
            }
            ZStack(alignment: .bottom) {
                BookBrowserWebView(model: browser)
                if let detected = browser.detected, !addressFocused {
                    detectionBanner(detected)
                        .padding(12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: browser.detected)
        }
        .navigationTitle(browser.title.isEmpty ? "浏览器找书" : browser.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .bottomBar) {
                Button { browser.webView?.goBack() } label: { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack)
                Button { browser.webView?.goForward() } label: { Image(systemName: "chevron.right") }
                    .disabled(!browser.canGoForward)
                Button { browser.webView?.reload() } label: { Image(systemName: "arrow.clockwise") }
                Spacer()
                Button {
                    convert()
                } label: {
                    if isConverting { ProgressView() } else { Label("转为书籍", systemImage: "book") }
                }
                .disabled(browser.url == nil || isConverting)
            }
        }
        .navigationDestination(item: $opening) { book in
            BookDetailView(source: book.source, bookUrl: book.bookUrl, fallbackName: book.name)
        }
        .alert("转为书籍", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("好") { message = nil }
        } message: {
            Text(message ?? "")
        }
        .task {
            let custom = (try? await env.webSearchEngineStore.all()) ?? []
            engines = WebSearchEngine.defaults + custom
            if browser.url == nil {
                if let initialURL {
                    browser.load(initialURL)
                } else {
                    addressFocused = true
                }
            }
        }
        .onChange(of: browser.url) { _, url in
            if !addressFocused { address = url?.absoluteString ?? address }
        }
    }

    private var addressBar: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("搜索引擎", selection: $engineID) {
                    ForEach(engines) { Text($0.name).tag($0.id) }
                }
            } label: {
                Text(engines.first { $0.id == engineID }?.name ?? "搜索")
                    .font(.subheadline)
                    .lineLimit(1)
            }
            TextField("搜索书名，或输入网址", text: $address)
                .textFieldStyle(.roundedBorder)
                .keyboardType(.webSearch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($addressFocused)
                .onSubmit(go)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private func detectionBanner(_ detected: BookBrowserModel.Detection) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "book.pages")
                .font(.title3)
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(detected.name.map { "检测到《\($0)》" } ?? "这一页像是小说")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(detected.isChapter ? "当前是章节页，会自动找到目录" : "可以直接转为书籍阅读")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("转为书籍") { convert() }
                .buttonStyle(.borderedProminent)
                .disabled(isConverting)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .shadow(color: .black.opacity(0.1), radius: 8, y: 2)
    }

    private func go() {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        addressFocused = false
        if let url = Self.directURL(text) {
            browser.load(url)
        } else if let engine = engines.first(where: { $0.id == engineID }), let url = engine.url(forQuery: text) {
            browser.load(url)
        }
    }

    /// `site.com/x`, `https://...`: a web address rather than a search.
    static func directURL(_ text: String) -> URL? {
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return URL(string: text) }
        guard !text.contains(" "), text.range(of: #"^[\w-]+(\.[\w-]+)+(:\d+)?(/.*)?$"#, options: .regularExpression) != nil else { return nil }
        return URL(string: "https://" + text)
    }

    private func convert() {
        guard let pageURL = browser.url?.absoluteString else { return }
        isConverting = true
        Task {
            defer { isConverting = false }
            let html = await browser.currentHTML()
            let kind = await Task.detached { WebBookDetector.classify(html: html, url: pageURL) }.value
            let bookUrl: String
            switch kind {
            case .book(let url): bookUrl = url
            case .chapter(let tocUrl): bookUrl = tocUrl
            case .unknown:
                message = "这一页看起来不是小说的目录或章节。打开这本书的目录页（或任意一章）再试。"
                return
            }
            guard var source = BookSource.webBook(forPage: pageURL, siteName: Self.siteName(fromTitle: browser.title), userAgent: Self.userAgent) else {
                message = "网址无法识别"
                return
            }
            // Keep a site's existing 网页转书 source (and any changes made to it).
            let existing = (try? await env.bookSourceStore.all()) ?? []
            if let saved = existing.first(where: { $0.bookSourceUrl == source.bookSourceUrl }) {
                source = saved
            } else {
                _ = try? await env.bookSourceStore.importSources([source])
            }
            let details = await Task.detached { WebBookDetector.bookDetails(html: html, baseURL: pageURL) }.value
            let name = kind == .book(url: pageURL) ? (details.name ?? browser.title) : (browser.detected?.name ?? browser.title)
            opening = OpenedWebBook(source: source, bookUrl: bookUrl, name: name)
        }
    }

    /// Titles end with the site's name ("斗罗大陆最新章节_笔趣阁"); a short last piece is it.
    static func siteName(fromTitle title: String) -> String? {
        let parts = title.components(separatedBy: CharacterSet(charactersIn: "_-|–—")).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count > 1, let last = parts.last, (2...12).contains(last.count) else { return nil }
        return last
    }
}

struct OpenedWebBook: Identifiable, Hashable {
    let source: BookSource
    let bookUrl: String
    let name: String
    var id: String { source.bookSourceUrl + "|" + bookUrl }

    static func == (a: OpenedWebBook, b: OpenedWebBook) -> Bool { a.id == b.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// The browser's live state, and the novel detection run after each page load.
@MainActor
final class BookBrowserModel: NSObject, ObservableObject, WKNavigationDelegate {
    struct Detection: Equatable {
        var name: String?
        var isChapter: Bool
    }

    @Published var url: URL?
    @Published var title = ""
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var progress: Double = 1
    @Published var detected: Detection?

    weak var webView: WKWebView?
    /// A load requested before the web view exists (opening the browser straight onto a search).
    private var pendingURL: URL?
    private var observations: [NSKeyValueObservation] = []
    private var detectionTask: Task<Void, Never>?

    func attach(_ webView: WKWebView) {
        self.webView = webView
        webView.navigationDelegate = self
        observations = [
            webView.observe(\.estimatedProgress) { [weak self] view, _ in Task { @MainActor in self?.progress = view.isLoading ? view.estimatedProgress : 1 } },
            webView.observe(\.url) { [weak self] view, _ in Task { @MainActor in self?.url = view.url } },
            webView.observe(\.title) { [weak self] view, _ in Task { @MainActor in self?.title = view.title ?? "" } },
            webView.observe(\.canGoBack) { [weak self] view, _ in Task { @MainActor in self?.canGoBack = view.canGoBack } },
            webView.observe(\.canGoForward) { [weak self] view, _ in Task { @MainActor in self?.canGoForward = view.canGoForward } },
            webView.observe(\.isLoading) { [weak self] view, _ in Task { @MainActor in if !view.isLoading { self?.progress = 1 } } },
        ]
        if let pendingURL {
            self.pendingURL = nil
            webView.load(URLRequest(url: pendingURL))
        }
    }

    func load(_ url: URL) {
        detected = nil
        if let webView {
            webView.load(URLRequest(url: url))
        } else {
            pendingURL = url
        }
    }

    func currentHTML() async -> String {
        guard let webView else { return "" }
        return await webView.evaluate("document.documentElement.outerHTML") as? String ?? ""
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        detected = nil
        detectionTask?.cancel()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        detectionTask?.cancel()
        detectionTask = Task { [weak self] in
            // Let late scripts fill the page in first.
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard let self, !Task.isCancelled, let url = webView.url?.absoluteString else { return }
            let html = await self.currentHTML()
            let result: Detection? = await Task.detached {
                switch WebBookDetector.classify(html: html, url: url) {
                case .book:
                    return Detection(name: WebBookDetector.bookDetails(html: html, baseURL: url).name, isChapter: false)
                case .chapter:
                    return Detection(name: nil, isChapter: true)
                case .unknown:
                    return nil
                }
            }.value
            guard !Task.isCancelled, webView.url?.absoluteString == url else { return }
            self.detected = result
        }
    }
}

private struct BookBrowserWebView: UIViewRepresentable {
    let model: BookBrowserModel

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.customUserAgent = WebBookBrowserView.userAgent
        webView.allowsBackForwardNavigationGestures = true
        model.attach(webView)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}
}
