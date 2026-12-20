import Foundation

/// A subscribed feed. Either a plain RSS/Atom URL (parsed directly by `RssFeedParser`), or -- like
/// Legado's own `RssSource` -- a web page plus scraping rules (`ruleArticles` for the list,
/// `ruleTitle`/`ruleLink`/... per article, `ruleContent` for the article body), evaluated by the
/// same rule engine book sources use (`RssRuleService`). Field names match Legado's JSON, so
/// imported Legado 订阅源 keep their rules.
public struct RssSource: Codable, Equatable, Identifiable, Sendable {
    public var sourceUrl: String
    public var sourceName: String
    public var sourceGroup: String?
    public var enabled: Bool
    /// Multi-line `分类名::URL` list (or bare URLs, one per line) -- same convention and same
    /// `ExploreKindParser` `BookSource.exploreUrl` already uses. Lets one subscription offer more
    /// than one feed (e.g. a site's separate "科技"/"财经" channels) as switchable category tabs
    /// instead of always only ever fetching `sourceUrl` itself. `nil`/blank means "just one feed."
    public var sortUrl: String?
    /// A plain `http(s)` login page URL -- reuses `SourceLoginView`'s existing WebView+cookie-capture
    /// flow (built for `BookSource`) via a throwaway `BookSource` wrapper carrying only this URL,
    /// rather than duplicating that whole mechanism for RSS sources. `nil` means no login gate.
    public var loginUrl: String?

    // Legado rule fields (all optional; a source without `ruleArticles` is a plain feed).
    public var sourceIcon: String?
    public var sourceComment: String?
    public var header: String?
    public var jsLib: String?
    /// List rule for the article list page; a leading "-" reverses the list.
    public var ruleArticles: String?
    /// Next list page: a rule giving its URL, or "PAGE" when the list URL has `{{page}}`.
    public var ruleNextPage: String?
    public var ruleTitle: String?
    public var rulePubDate: String?
    public var ruleDescription: String?
    public var ruleImage: String?
    public var ruleLink: String?
    /// Rule for the article body on the article page; empty means "show the page itself".
    public var ruleContent: String?
    /// The source is one page (e.g. a site), opened directly instead of listing articles.
    public var singleUrl: Bool?
    public var customOrder: Int?

    public var id: String { sourceUrl }

    /// Whether articles come from scraping rules rather than an RSS/Atom feed.
    public var usesRules: Bool {
        !(ruleArticles ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public init(
        sourceUrl: String, sourceName: String, sourceGroup: String? = nil, enabled: Bool = true,
        sortUrl: String? = nil, loginUrl: String? = nil
    ) {
        self.sourceUrl = sourceUrl
        self.sourceName = sourceName
        self.sourceGroup = sourceGroup
        self.enabled = enabled
        self.sortUrl = sortUrl
        self.loginUrl = loginUrl
    }
}
