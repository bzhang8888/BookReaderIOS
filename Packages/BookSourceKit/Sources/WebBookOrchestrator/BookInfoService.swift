import Foundation
import BookSourceModel
import RuleEngine
import NetworkClient

/// Fetches and extracts a book's detail page, mirroring Legado's `BookInfo.analyzeBookInfo` flow.
public enum BookInfoService {
    public static func fetchBookInfo(
        source: BookSource,
        bookURL: String,
        httpClient: HTTPClient,
        book: [String: String] = [:]
    ) async throws -> BookInfo {
        if source.isWebBook {
            return try await WebBookService.bookInfo(source: source, bookURL: bookURL, httpClient: httpClient)
        }
        let rule = source.ruleBookInfo ?? BookInfoRule()
        let response = try await SourceFetcher.fetch(bookURL, source: source, httpClient: httpClient)
        var content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
        var bookFields = book
        bookFields["bookUrl"] = bookFields["bookUrl"] ?? bookURL
        bookFields["origin"] = source.bookSourceUrl
        let context = SourceFetcher.context(source: source, response: response, book: bookFields)

        // A non-blank `init` rule narrows the extraction root before the rest of the fields run
        // (e.g. isolating a single result card out of a page that also has unrelated content).
        if let initRule = rule.initRule, !initRule.isEmpty {
            let items = try RuleEngine.extractItems(initRule, from: content, context: context)
            if let first = items.first { content = first }
        }

        func extract(_ ruleString: String?) throws -> String? {
            guard let ruleString, !ruleString.isEmpty else { return nil }
            let value = try RuleEngine.extractString(ruleString, from: content, context: context)
            return (value?.isEmpty ?? true) ? nil : value
        }

        // Like Legado, a broken optional field (a JS slip in lastChapter, say) is logged and
        // left empty instead of failing the whole detail page; only name and tocUrl must work.
        func optional(_ ruleString: String?) -> String? {
            do { return try extract(ruleString) } catch {
                context.log("详情字段出错（已忽略）: \(error)")
                return nil
            }
        }

        let coverUrl = optional(rule.coverUrl).map { URLResolver.resolve($0, against: response.finalURL) }
        let rawTocUrl = try extract(rule.tocUrl)
        let tocUrl = rawTocUrl.map { SourceFetcher.absoluteURL($0, against: response.finalURL) } ?? bookURL

        return BookInfo(
            name: try extract(rule.name),
            author: optional(rule.author),
            intro: optional(rule.intro),
            kind: optional(rule.kind),
            lastChapter: optional(rule.lastChapter),
            updateTime: optional(rule.updateTime),
            coverUrl: coverUrl,
            tocUrl: tocUrl,
            wordCount: optional(rule.wordCount)
        )
    }
}
