import Foundation
import BookSourceModel
import RuleEngine
import NetworkClient

/// Fetches and extracts a source's search-results page, mirroring Legado's `BookList.analyzeBookList`
/// (search variant) flow.
public enum SearchService {
    public static func search(
        source: BookSource, keyword: String, page: Int = 1, httpClient: HTTPClient
    ) async throws -> [SearchResult] {
        guard let searchUrlTemplate = source.searchUrl, !searchUrlTemplate.isEmpty else { return [] }
        let rule = source.ruleSearch ?? SearchRule()

        let (bookListRule, reversed) = ListRulePrefix.strip(rule.bookList ?? "")
        guard !bookListRule.isEmpty else { return [] }

        let template = try SourceFetcher.resolveTemplateURL(searchUrlTemplate, source: source, key: keyword, page: page)
        let built = try SearchURLBuilder.build(
            searchUrl: template, keyword: keyword, page: page, baseHeaders: SourceFetcher.headers(for: source),
            resolveAgainst: source.bookSourceUrl,
            context: SourceFetcher.context(source: source, response: nil, key: keyword, page: page)
        )
        let options = RuleURLOptions.parse(template)
        let response = try await httpClient.fetch(HTTPRequest(
            url: built.url, method: built.method, headers: built.headers,
            body: built.body?.data(using: .utf8), useWebView: options.webView, webJs: options.webJs
        ))
        let content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
        let context = SourceFetcher.context(source: source, response: response, key: keyword, page: page)
        let items = try RuleEngine.extractItems(bookListRule, from: content, context: context)

        func extract(_ ruleString: String?, from item: RuleContent) throws -> String? {
            guard let ruleString, !ruleString.isEmpty else { return nil }
            let value = try RuleEngine.extractString(ruleString, from: item, context: context)
            return (value?.isEmpty ?? true) ? nil : value
        }

        var results: [SearchResult] = []
        for item in items {
            guard let rawBookUrl = try extract(rule.bookUrl, from: item) else { continue }
            let bookUrl = SourceFetcher.absoluteURL(rawBookUrl, against: response.finalURL)
            // Optional fields: a broken rule leaves the field empty (as in Legado) rather than
            // dropping the whole result list.
            func optional(_ ruleString: String?) -> String? {
                do { return try extract(ruleString, from: item) } catch {
                    context.log("书籍字段出错（已忽略）: \(error)")
                    return nil
                }
            }
            let coverUrl = optional(rule.coverUrl).map {
                URLResolver.resolve($0, against: response.finalURL)
            }
            results.append(SearchResult(
                bookSourceUrl: source.bookSourceUrl,
                bookSourceName: source.bookSourceName,
                name: try extract(rule.name, from: item) ?? "",
                author: optional(rule.author),
                intro: optional(rule.intro),
                kind: optional(rule.kind),
                lastChapter: optional(rule.lastChapter),
                updateTime: optional(rule.updateTime),
                bookUrl: bookUrl,
                coverUrl: coverUrl,
                wordCount: optional(rule.wordCount)
            ))
        }
        if reversed { results.reverse() }
        return results
    }
}
