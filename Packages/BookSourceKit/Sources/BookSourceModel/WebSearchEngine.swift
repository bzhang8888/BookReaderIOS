import Foundation

/// A user-editable web search engine for the reader's "划词搜索" panel -- confirmed against
/// Legado_Max's real `ReadWebSearchPanel.kt` that this is Bing/Baidu built in plus user-added
/// custom engines, not a book-source-style rule DSL. `urlTemplate` is a plain string with a
/// `{{query}}` placeholder, substituted with a percent-encoded query -- no JS evaluation needed
/// (unlike book sources' `{{ }}`), since this is just a URL, not a scraping rule.
public struct WebSearchEngine: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var urlTemplate: String

    public init(id: String = UUID().uuidString, name: String, urlTemplate: String) {
        self.id = id
        self.name = name
        self.urlTemplate = urlTemplate
    }

    /// The reference reading app's 搜索网页 row offers 百度/神马/360/搜狗/微软/谷歌; the same six,
    /// mobile pages where the engine has one (they're shown in a phone-sized browser).
    public static let defaults: [WebSearchEngine] = [
        WebSearchEngine(id: "builtin.baidu", name: "百度", urlTemplate: "https://www.baidu.com/s?wd={{query}}"),
        WebSearchEngine(id: "builtin.shenma", name: "神马", urlTemplate: "https://m.sm.cn/s?q={{query}}"),
        WebSearchEngine(id: "builtin.so360", name: "360", urlTemplate: "https://m.so.com/s?q={{query}}"),
        WebSearchEngine(id: "builtin.sogou", name: "搜狗", urlTemplate: "https://m.sogou.com/web/searchList.jsp?keyword={{query}}"),
        WebSearchEngine(id: "builtin.bing", name: "必应", urlTemplate: "https://www.bing.com/search?q={{query}}"),
        WebSearchEngine(id: "builtin.google", name: "谷歌", urlTemplate: "https://www.google.com/search?q={{query}}")
    ]

    public func url(forQuery query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed
        let urlString = urlTemplate.replacingOccurrences(of: "{{query}}", with: encoded)
        return URL(string: urlString)
    }
}
