import SwiftUI
import BookSourceModel
import WebBookOrchestrator

struct RssArticleListView: View {
    let source: RssSource

    @EnvironmentObject private var env: AppEnvironment
    @State private var articles: [RssArticle] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    /// Parsed from `source.sortUrl` the same way `ExploreView` parses `BookSource.exploreUrl` --
    /// empty when the source only offers one feed, in which case no chip row shows at all and
    /// `load()` just fetches `source.sourceUrl` directly (via `selectedKind == nil`).
    @State private var kinds: [ExploreKind] = []
    @State private var selectedKind: ExploreKind?
    @State private var favoritedLinks: Set<String> = []
    @State private var readLinks: Set<String> = []
    @State private var isShowingLogin = false
    /// Rule-based sources (`RssRuleService`): the next list page, when the source has one.
    @State private var nextPageURL: String?
    @State private var isLoadingMore = false

    var body: some View {
        VStack(spacing: 0) {
            categoryChipsRow
            List {
                ForEach(articles) { article in
                    articleRow(article)
                }
                if nextPageURL != nil {
                    HStack {
                        Spacer()
                        if isLoadingMore {
                            ProgressView()
                        } else {
                            Button("加载更多") { Task { await loadMore() } }
                        }
                        Spacer()
                    }
                    .onAppear { Task { await loadMore() } }
                }
            }
            .listStyle(.plain)
        }
        .overlay { articleListOverlay }
        .navigationTitle(source.sourceName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .refreshable { await load() }
        .task { await initialLoad() }
        // Refreshes `readLinks` (a cheap local file read, not a network fetch) every time this list
        // becomes visible again -- including when popping back from `RssArticleReaderView`, which is
        // what actually marks an article read. `.task` alone wouldn't refire for that since this
        // view instance itself never goes away, just gets covered and re-exposed by the push/pop.
        .onAppear { Task { await refreshReadLinks() } }
        .sheet(isPresented: $isShowingLogin) {
            SourceLoginView(source: BookSource(
                bookSourceUrl: source.sourceUrl, bookSourceName: source.sourceName, loginUrl: source.loginUrl
            ))
        }
    }

    @ViewBuilder
    private var categoryChipsRow: some View {
        if !kinds.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(kinds, id: \.url) { kind in
                        Button {
                            Task { await selectKind(kind) }
                        } label: {
                            Text(kind.name)
                                .font(.caption)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    kind.url == selectedKind?.url
                                        ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.1),
                                    in: Capsule()
                                )
                                .foregroundStyle(kind.url == selectedKind?.url ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
            }
            Divider()
        }
    }

    /// `NavigationLink` + a sibling favorite `Button`, not a button nested *inside* the
    /// `NavigationLink`'s own label -- same tap-swallowing gotcha `ExploreView.resultRow`'s doc
    /// comment already documents for this exact shape.
    @ViewBuilder
    private func articleRow(_ article: RssArticle) -> some View {
        let isRead = readLinks.contains(article.link)
        HStack(alignment: .top, spacing: 8) {
            NavigationLink {
                RssArticleReaderView(article: article, source: source)
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(article.title)
                            .font(.headline)
                            .fontWeight(isRead ? .regular : .bold)
                            .foregroundStyle(isRead ? .secondary : .primary)
                            .lineLimit(2)
                        if let summary = article.summary, !summary.isEmpty, source.usesRules {
                            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                        if let pubDate = article.pubDate, !pubDate.isEmpty {
                            Text(pubDate).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if let image = article.image, let url = URL(string: image) {
                        AsyncImage(url: url) { phase in
                            if let picture = phase.image {
                                picture.resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Color.secondary.opacity(0.1)
                            }
                        }
                        .frame(width: 72, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            favoriteButton(article)
        }
    }

    @ViewBuilder
    private func favoriteButton(_ article: RssArticle) -> some View {
        let isFavorited = favoritedLinks.contains(article.link)
        Button {
            Task { await toggleFavorite(article) }
        } label: {
            Image(systemName: isFavorited ? "star.fill" : "star")
                .foregroundStyle(isFavorited ? Color.yellow : Color.secondary)
                .frame(width: 32, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var articleListOverlay: some View {
        if isLoading {
            ProgressView()
        } else if let errorMessage {
            ContentUnavailableView("加载失败", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
        } else if articles.isEmpty {
            ContentUnavailableView("没有文章", systemImage: "doc.text")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if source.loginUrl != nil {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    isShowingLogin = true
                } label: {
                    Image(systemName: "person.crop.circle")
                }
            }
        }
    }

    private func initialLoad() async {
        kinds = ExploreKindParser.parse(source.sortUrl ?? "")
        selectedKind = kinds.first
        favoritedLinks = Set((try? await env.rssFavoriteStore.all())?.map(\.link) ?? [])
        await refreshReadLinks()
        await load()
    }

    private func refreshReadLinks() async {
        readLinks = (try? await env.rssReadStore.readLinks()) ?? []
    }

    private func selectKind(_ kind: ExploreKind) async {
        selectedKind = kind
        await load()
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        do {
            if source.usesRules {
                let page = try await RssRuleService.fetchArticles(source: source, url: selectedKind?.url, httpClient: env.httpClient)
                articles = page.articles
                nextPageURL = page.nextPageURL
            } else {
                articles = try await RssFeedService.fetchArticles(source: source, url: selectedKind?.url, httpClient: env.httpClient)
                nextPageURL = nil
            }
        } catch {
            errorMessage = "\(error)"
        }
        isLoading = false
    }

    private func loadMore() async {
        guard let next = nextPageURL, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        guard let page = try? await RssRuleService.fetchNextPage(
            source: source, listURL: selectedKind?.url, nextPageURL: next, httpClient: env.httpClient
        ) else {
            nextPageURL = nil
            return
        }
        let known = Set(articles.map(\.link))
        let fresh = page.articles.filter { !known.contains($0.link) }
        articles += fresh
        // Stop when a "next page" brings nothing new (some sites loop back to page 1).
        nextPageURL = fresh.isEmpty ? nil : page.nextPageURL
    }

    private func toggleFavorite(_ article: RssArticle) async {
        if favoritedLinks.contains(article.link) {
            try? await env.rssFavoriteStore.remove(link: article.link)
            favoritedLinks.remove(article.link)
        } else {
            try? await env.rssFavoriteStore.add(RssFavoriteArticle(
                link: article.link, title: article.title, sourceUrl: source.sourceUrl, sourceName: source.sourceName,
                pubDate: article.pubDate, summary: article.summary
            ))
            favoritedLinks.insert(article.link)
        }
    }
}

struct RssArticleReaderView: View {
    let article: RssArticle
    /// The 订阅源 the article came from -- with a `ruleContent` its body is extracted by rule and
    /// shown on its own (no site chrome); otherwise the article page itself is shown.
    var source: RssSource?

    @EnvironmentObject private var env: AppEnvironment
    @State private var extractedHTML: String?
    @State private var isExtracting = false
    @State private var extractionFailed = false

    private var usesContentRule: Bool {
        !(source?.ruleContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Group {
            if usesContentRule && !extractionFailed {
                if let extractedHTML {
                    WebArticleHTMLView(html: RssArticleHTML.page(title: article.title, body: extractedHTML), baseURL: URL(string: article.link))
                } else {
                    ProgressView("正在加载正文…")
                }
            } else if let url = URL(string: article.link) {
                WebArticleView(url: url)
            } else {
                ContentUnavailableView("链接无效", systemImage: "link.badge.plus")
            }
        }
        .navigationTitle(article.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let url = URL(string: article.link) {
                ToolbarItem(placement: .primaryAction) {
                    Link(destination: url) { Image(systemName: "safari") }
                }
            }
        }
        .task {
            try? await env.rssReadStore.markRead(article.link)
            guard usesContentRule, let source, extractedHTML == nil else { return }
            do {
                if let html = try await RssRuleService.fetchContent(source: source, link: article.link, httpClient: env.httpClient),
                   !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    extractedHTML = html
                } else {
                    extractionFailed = true
                }
            } catch {
                extractionFailed = true
            }
        }
    }
}

/// A readable page around a rule-extracted article body.
enum RssArticleHTML {
    static func page(title: String, body: String) -> String {
        let safeTitle = title
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
        :root { color-scheme: light dark; }
        body { font: -apple-system-body; line-height: 1.7; margin: 16px 18px 40px; word-wrap: break-word; }
        h1 { font-size: 1.3em; line-height: 1.4; }
        img, video { max-width: 100%; height: auto; }
        pre, code { white-space: pre-wrap; }
        </style></head><body><h1>\(safeTitle)</h1>\(body)</body></html>
        """
    }
}
