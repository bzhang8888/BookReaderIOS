import Foundation
import BookSourceModel
import RuleEngine
import NetworkClient

/// Legado-style rule-based 订阅源: the article list is scraped from a web page with
/// `ruleArticles` (+ `ruleTitle`/`rulePubDate`/`ruleDescription`/`ruleImage`/`ruleLink` per item),
/// further pages come from `ruleNextPage`, and an article's body from `ruleContent` on its own
/// page. Everything runs through the book-source rule engine (CSS/XPath/JSONPath/regex/JS, URL
/// options, `{{page}}` templates, headers, jsLib) by treating the 订阅源 as a throwaway
/// `BookSource` -- the same way `ExploreService` handles a 发现 page.
public enum RssRuleService {
    public struct Page: Sendable {
        public var articles: [RssArticle]
        /// The next list page's URL, when there is one.
        public var nextPageURL: String?
    }

    static func bookSource(for rss: RssSource) -> BookSource {
        BookSource(
            bookSourceUrl: rss.sourceUrl, bookSourceName: rss.sourceName,
            header: rss.header, loginUrl: rss.loginUrl, jsLib: rss.jsLib
        )
    }

    /// One list page. `url` is a category URL from `sortUrl` (default: `sourceUrl`); `page` is
    /// substituted into `{{page}}`.
    public static func fetchArticles(source rss: RssSource, url: String? = nil, page: Int = 1, httpClient: HTTPClient) async throws -> Page {
        let source = bookSource(for: rss)
        let (listRule, reversed) = ListRulePrefix.strip(rss.ruleArticles ?? "")
        guard !listRule.isEmpty else { return Page(articles: [], nextPageURL: nil) }

        let template = try SourceFetcher.resolveTemplateURL(url ?? rss.sourceUrl, source: source, key: "", page: page)
        let built = try SearchURLBuilder.build(
            searchUrl: template, keyword: "", page: page, baseHeaders: SourceFetcher.headers(for: source),
            resolveAgainst: rss.sourceUrl,
            context: SourceFetcher.context(source: source, response: nil, key: "", page: page)
        )
        let options = RuleURLOptions.parse(template)
        let response = try await httpClient.fetch(HTTPRequest(
            url: built.url, method: built.method, headers: built.headers,
            body: built.body?.data(using: .utf8), useWebView: options.webView, webJs: options.webJs
        ))
        let content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
        let context = SourceFetcher.context(source: source, response: response, key: "", page: page)
        let items = try RuleEngine.extractItems(listRule, from: content, context: context)

        func field(_ rule: String?, _ item: RuleContent) -> String? {
            guard let rule, !rule.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            do {
                let value = try RuleEngine.extractString(rule, from: item, context: context)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (value?.isEmpty ?? true) ? nil : value
            } catch {
                context.log("订阅源字段出错（已忽略）: \(error)")
                return nil
            }
        }

        var articles: [RssArticle] = []
        var seen = Set<String>()
        for item in items {
            guard let rawLink = field(rss.ruleLink, item) else { continue }
            let link = SourceFetcher.absoluteURL(rawLink, against: response.finalURL)
            guard seen.insert(link).inserted else { continue }
            let title = field(rss.ruleTitle, item) ?? link
            articles.append(RssArticle(
                title: title, link: link,
                pubDate: field(rss.rulePubDate, item),
                summary: field(rss.ruleDescription, item).map { HTMLTextFormatter.plainText(from: $0) },
                image: field(rss.ruleImage, item).map { URLResolver.resolve($0, against: response.finalURL) }
            ))
        }
        if reversed { articles.reverse() }

        var next: String?
        let nextRule = (rss.ruleNextPage ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if nextRule.uppercased() == "PAGE" {
            next = articles.isEmpty ? nil : "page:\(page + 1)"
        } else if !nextRule.isEmpty, let raw = field(nextRule, content) {
            let resolved = SourceFetcher.absoluteURL(raw, against: response.finalURL)
            if resolved != response.finalURL { next = resolved }
        }
        return Page(articles: articles, nextPageURL: next)
    }

    /// The page after `current`: "page:N" means the same list URL with `{{page}}` = N.
    public static func fetchNextPage(
        source rss: RssSource, listURL: String?, nextPageURL: String, httpClient: HTTPClient
    ) async throws -> Page {
        if nextPageURL.hasPrefix("page:"), let page = Int(nextPageURL.dropFirst(5)) {
            return try await fetchArticles(source: rss, url: listURL, page: page, httpClient: httpClient)
        }
        return try await fetchArticles(source: rss, url: nextPageURL, page: 1, httpClient: httpClient)
    }

    /// The article body (HTML) by `ruleContent`, or `nil` when the source has no content rule
    /// (the article page is then shown as is).
    public static func fetchContent(source rss: RssSource, link: String, httpClient: HTTPClient) async throws -> String? {
        let rule = (rss.ruleContent ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return nil }
        let source = bookSource(for: rss)
        let options = RuleURLOptions.parse(link)
        let response = try await httpClient.fetch(HTTPRequest(
            url: options.url, headers: SourceFetcher.headers(for: source),
            useWebView: options.webView, webJs: options.webJs
        ))
        let content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
        let context = SourceFetcher.context(source: source, response: response)
        return try RuleEngine.extractString(rule, from: content, context: context)
    }
}
