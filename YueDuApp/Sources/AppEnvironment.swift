import Foundation
import NetworkClient
import Persistence
import WebBookOrchestrator
import RuleEngine

/// Shared app-wide dependencies (persistence stores, network client), created once and injected
/// into the view hierarchy via `.environmentObject`.
@MainActor
final class AppEnvironment: ObservableObject {
    let bookSourceStore: BookSourceStore
    let bookSourceTrashStore: BookSourceTrashStore
    let bookSourceSubscriptionStore: BookSourceSubscriptionStore
    let shelfStore: ShelfStore
    let replaceRuleStore: ReplaceRuleStore
    let rssSourceStore: RssSourceStore
    let rssFavoriteStore: RssFavoriteStore
    let rssReadStore: RssReadStore
    /// 阅读时长 per book per day (阅读统计).
    let readingTimeStore: ReadingTimeStore
    /// 划线 / 笔记.
    let annotationStore: TextAnnotationStore
    let aiProviderStore: AIProviderStore
    let highlightRuleStore: HighlightRuleStore
    let tagGroupRuleStore: TagGroupRuleStore
    let localBookStore: LocalBookStore
    let searchHistoryStore: SearchHistoryStore
    let chapterCacheStore: ChapterCacheStore
    let bookmarkStore: BookmarkStore
    let txtSplitRuleStore: TxtSplitRuleStore
    let loginCookieStore: LoginCookieStore
    let shelfGroupStore: ShelfGroupStore
    /// Registered 书源 group names -- same generic "can exist with zero members" store
    /// `shelfGroupStore` uses (see `ShelfGroupStore`'s own doc comment), just pointed at its own
    /// file. `SourceGroupManagementView` merges this with whatever group names are still in live use
    /// across `bookSourceStore`, same pattern as `ShelfGroupManagementView` already does for books.
    let bookSourceGroupStore: ShelfGroupStore
    /// Registered 净化规则 group names -- same reused-generic-store story as `bookSourceGroupStore`.
    let replaceRuleGroupStore: ShelfGroupStore
    /// Registered 高亮规则 group names -- same reused-generic-store story as `bookSourceGroupStore`.
    let highlightRuleGroupStore: ShelfGroupStore
    let dictRuleStore: DictRuleStore
    let webSearchEngineStore: WebSearchEngineStore
    let httpTTSEngineStore: HttpTTSEngineStore
    let httpTTSCache: HttpTTSCache
    let coverGalleryStore: CoverGalleryStore
    /// Legado-style 封面图集: image groups, one of which can supply default covers.
    let coverGalleryGroupStore: CoverGalleryGroupStore
    /// 换源 thumbs-up/down (see `SourceScoreStore`).
    let sourceScoreStore: SourceScoreStore
    /// Recent 换源 search results per book, so reopening the sheet is instant (30 minutes).
    /// 换源 results per book (see `ChangeSourceSearchState`), kept for 12 hours this launch.
    let changeSourceCache = ExpiringCache<ChangeSourceSearchState>(lifetime: 12 * 3600)
    let sourceVariableStore: SourceVariableStore
    let httpClient: any HTTPClient
    #if canImport(Network)
    let lanWebServer: LANWebServer
    #endif

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        bookSourceStore = BookSourceStore(fileURL: appSupport.appendingPathComponent("book_sources.json"))
        bookSourceTrashStore = BookSourceTrashStore(fileURL: appSupport.appendingPathComponent("book_source_trash.json"))
        bookSourceSubscriptionStore = BookSourceSubscriptionStore(fileURL: appSupport.appendingPathComponent("book_source_subscriptions.json"))
        shelfStore = ShelfStore(fileURL: appSupport.appendingPathComponent("shelf.json"))
        replaceRuleStore = ReplaceRuleStore(fileURL: appSupport.appendingPathComponent("replace_rules.json"))
        rssSourceStore = RssSourceStore(fileURL: appSupport.appendingPathComponent("rss_sources.json"))
        rssFavoriteStore = RssFavoriteStore(fileURL: appSupport.appendingPathComponent("rss_favorites.json"))
        rssReadStore = RssReadStore(fileURL: appSupport.appendingPathComponent("rss_read.json"))
        readingTimeStore = ReadingTimeStore(fileURL: appSupport.appendingPathComponent("reading_time.json"))
        annotationStore = TextAnnotationStore(fileURL: appSupport.appendingPathComponent("annotations.json"))
        aiProviderStore = AIProviderStore(fileURL: appSupport.appendingPathComponent("ai_providers.json"))
        highlightRuleStore = HighlightRuleStore(fileURL: appSupport.appendingPathComponent("highlight_rules.json"))
        tagGroupRuleStore = TagGroupRuleStore(fileURL: appSupport.appendingPathComponent("tag_group_rules.json"))
        localBookStore = LocalBookStore(fileURL: appSupport.appendingPathComponent("local_books.json"))
        searchHistoryStore = SearchHistoryStore(fileURL: appSupport.appendingPathComponent("search_history.json"))
        chapterCacheStore = ChapterCacheStore(directory: appSupport.appendingPathComponent("chapter_cache", isDirectory: true))
        bookmarkStore = BookmarkStore(fileURL: appSupport.appendingPathComponent("bookmarks.json"))
        txtSplitRuleStore = TxtSplitRuleStore(fileURL: appSupport.appendingPathComponent("txt_split_rules.json"))
        loginCookieStore = LoginCookieStore(fileURL: appSupport.appendingPathComponent("login_cookies.json"))
        shelfGroupStore = ShelfGroupStore(fileURL: appSupport.appendingPathComponent("shelf_groups.json"))
        bookSourceGroupStore = ShelfGroupStore(fileURL: appSupport.appendingPathComponent("book_source_groups.json"))
        replaceRuleGroupStore = ShelfGroupStore(fileURL: appSupport.appendingPathComponent("replace_rule_groups.json"))
        highlightRuleGroupStore = ShelfGroupStore(fileURL: appSupport.appendingPathComponent("highlight_rule_groups.json"))
        dictRuleStore = DictRuleStore(fileURL: appSupport.appendingPathComponent("dict_rules.json"))
        webSearchEngineStore = WebSearchEngineStore(fileURL: appSupport.appendingPathComponent("web_search_engines.json"))
        httpTTSEngineStore = HttpTTSEngineStore(fileURL: appSupport.appendingPathComponent("http_tts_engines.json"))
        httpTTSCache = HttpTTSCache(directory: appSupport.appendingPathComponent("http_tts_cache", isDirectory: true))
        coverGalleryStore = CoverGalleryStore(fileURL: appSupport.appendingPathComponent("cover_gallery.json"))
        sourceScoreStore = SourceScoreStore(fileURL: appSupport.appendingPathComponent("source_scores.json"))
        coverGalleryGroupStore = CoverGalleryGroupStore(
            fileURL: appSupport.appendingPathComponent("cover_gallery_groups.json"),
            imageDirectory: appSupport.appendingPathComponent("cover_gallery_images", isDirectory: true)
        )
        sourceVariableStore = SourceVariableStore(fileURL: appSupport.appendingPathComponent("source_variables.json"))
        // URLSession, with an off-screen browser behind it for `webView: true` pages and
        // Cloudflare challenges (see `WebViewHTTPClient`).
        httpClient = WebViewHTTPClient()
        CapabilityScanner.webViewAvailable = true
        #if canImport(Network)
        lanWebServer = LANWebServer(
            shelfStore: shelfStore, bookSourceStore: bookSourceStore,
            chapterCacheStore: chapterCacheStore, httpClient: httpClient
        )
        #endif

        let cookieStore = loginCookieStore
        Task { await Self.reinjectSavedCookies(from: cookieStore) }
    }

    /// A WebView's cookie jar and `URLSession`'s `HTTPCookieStorage.shared` are separate stores on
    /// iOS -- cookies captured during a book-source login (see `SourceLoginView`) get copied into
    /// the shared storage right after capture, but that copy only lives in memory for the current
    /// process. This repopulates it from disk once at launch so a login from a previous session
    /// keeps working without the user having to log in again every time the app restarts.
    private static func reinjectSavedCookies(from store: LoginCookieStore) async {
        guard let all = try? await store.allCookies() else { return }
        for (_, cookies) in all {
            for saved in cookies {
                var properties: [HTTPCookiePropertyKey: Any] = [
                    .name: saved.name,
                    .value: saved.value,
                    .domain: saved.domain,
                    .path: saved.path,
                    .secure: saved.isSecure
                ]
                if let expiresAt = saved.expiresAt {
                    properties[.expires] = expiresAt
                }
                if let cookie = HTTPCookie(properties: properties) {
                    HTTPCookieStorage.shared.setCookie(cookie)
                }
            }
        }
    }
}

extension AppEnvironment {
    /// Keeps the shelf's 本地 entries matching the local books (see `LocalShelfSync`) -- call after
    /// importing or deleting local books. Reads the whole local library, so not on every refresh.
    func syncLocalShelf() async {
        let local = (try? await localBookStore.all()) ?? []
        _ = try? await shelfStore.syncLocalBooks(local)
    }
}
