import Foundation
import BookSourceModel
import RuleEngine
import NetworkClient

/// Fetches and merges a book's table of contents, mirroring Legado's `BookChapterList` flow.
///
/// `nextTocUrl` pagination is a genuine three-way branch in the real implementation, not a
/// design choice: zero next-page URLs means the list is done; exactly one means "follow this
/// single link repeatedly" (serial, since each page usually only reveals the *next* link once
/// fetched); two or more means the source handed back an explicit, complete list of page URLs
/// up front, safe to fetch concurrently. Supporting only one shape under-fetches or infinite-loops
/// on sources built the other way.
public enum TocService {
    public static func fetchChapterList(
        source: BookSource,
        tocURL: String,
        httpClient: HTTPClient,
        book: [String: String] = [:]
    ) async throws -> [BookChapter] {
        if source.isWebBook {
            return try await WebBookService.chapters(source: source, tocURL: tocURL, httpClient: httpClient)
        }
        let rule = source.ruleToc ?? TocRule()
        var bookFields = book
        bookFields["tocUrl"] = tocURL
        bookFields["origin"] = source.bookSourceUrl

        if let preUpdateJs = rule.preUpdateJs, !preUpdateJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard JSRuntime.isAvailable else {
                throw RuleEngineError.notYetImplemented("ruleToc.preUpdateJs needs JavaScriptCore")
            }
            // Runs for its side effects (variables, cookies) before the list is fetched.
            let context = SourceFetcher.context(source: source, response: nil, baseURL: tocURL, book: bookFields)
            let script = RuleSegmenter.containsJS(preUpdateJs) ? preUpdateJs : "@js:" + preUpdateJs
            _ = try? RuleEngine.extractString(script, from: .json(.null), context: context)
        }

        let (chapterListRule, reversed) = ListRulePrefix.strip(rule.chapterList ?? "")
        guard !chapterListRule.isEmpty else { return [] }

        let firstResponse = try await SourceFetcher.fetch(tocURL, source: source, httpClient: httpClient)
        let firstPage = try extractPage(rule: rule, chapterListRule: chapterListRule, response: firstResponse, source: source, book: bookFields)

        var chapters: [BookChapter] = []
        var seenURLs = Set<String>()
        appendUnique(firstPage.chapters, to: &chapters, seen: &seenURLs)

        var visitedPages: Set<String> = [firstResponse.finalURL]

        switch firstPage.nextURLs.count {
        case 0:
            break

        case 1:
            var nextURL: String? = firstPage.nextURLs[0]
            while let url = nextURL, !visitedPages.contains(url) {
                visitedPages.insert(url)
                let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient)
                let page = try extractPage(rule: rule, chapterListRule: chapterListRule, response: response, source: source, book: bookFields)
                appendUnique(page.chapters, to: &chapters, seen: &seenURLs)
                nextURL = page.nextURLs.first
            }

        default:
            let urls = firstPage.nextURLs.filter { !visitedPages.contains($0) }
            var pagesByIndex: [Int: [BookChapter]] = [:]
            try await withThrowingTaskGroup(of: (Int, [BookChapter]).self) { group in
                for (offset, url) in urls.enumerated() {
                    group.addTask {
                        let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient)
                        let page = try extractPage(rule: rule, chapterListRule: chapterListRule, response: response, source: source, book: bookFields)
                        return (offset, page.chapters)
                    }
                }
                for try await (offset, pageChapters) in group {
                    pagesByIndex[offset] = pageChapters
                }
            }
            for offset in 0..<urls.count {
                appendUnique(pagesByIndex[offset] ?? [], to: &chapters, seen: &seenURLs)
            }
        }

        if reversed { chapters.reverse() }
        return chapters.enumerated().map { $0.element.reindexed($0.offset) }
    }

    // MARK: - Single-page extraction

    private struct Page {
        var chapters: [BookChapter]
        var nextURLs: [String]
    }

    private static func extractPage(
        rule: TocRule, chapterListRule: String, response: HTTPResponse, source: BookSource, book: [String: String]
    ) throws -> Page {
        let baseURL = response.finalURL
        let content = try RuleContent.parse(body: response.body, baseURL: baseURL)
        let context = SourceFetcher.context(source: source, response: response, book: book)
        let items = try RuleEngine.extractItems(chapterListRule, from: content, context: context)

        var chapters: [BookChapter] = []
        for item in items {
            let title = try RuleEngine.extractString(rule.chapterName ?? "", from: item, context: context) ?? ""
            let isVolume = (try? RuleEngine.extractString(rule.isVolume ?? "", from: item, context: context)).isTrueFlag()
            let chapterUrlRule = rule.chapterUrl ?? ""
            let rawURL = chapterUrlRule.isEmpty ? "" : (try RuleEngine.extractString(chapterUrlRule, from: item, context: context) ?? "")
            // Legado: no chapter URL means the chapter lives on the toc page itself (single-page
            // books), and a volume heading gets its title as a stand-in key.
            if rawURL.isEmpty && !chapterUrlRule.isEmpty && !isVolume { continue }
            // `javascript:void(0)` placeholders (locked/teaser rows) can never be fetched.
            if rawURL.lowercased().hasPrefix("javascript:") { continue }
            let url = rawURL.isEmpty ? (isVolume ? title + "#\(chapters.count)" : baseURL) : SourceFetcher.absoluteURL(rawURL, against: baseURL)
            let info = try? RuleEngine.extractString(rule.updateTime ?? "", from: item, context: context)
            let isVip = (try? RuleEngine.extractString(rule.isVip ?? "", from: item, context: context)).isTrueFlag()
            let isPay = (try? RuleEngine.extractString(rule.isPay ?? "", from: item, context: context)).isTrueFlag()
            // Legado packs an optional word count into the same `updateTime` info string
            // ("2024-01-01 3256字"); split it out for the TOC's 字数 column, keep the rest as `tag`.
            // A volume header's info is its own tag, never a word count.
            let (wordCount, tag) = isVolume ? (nil, info) : ChapterWordCount.extract(fromInfo: info)
            chapters.append(BookChapter(
                index: chapters.count, title: title, url: url,
                isVolume: isVolume, isVip: isVip, isPay: isPay, tag: tag, wordCount: wordCount
            ))
        }

        var nextURLs: [String] = []
        if let nextRule = rule.nextTocUrl, !nextRule.isEmpty {
            nextURLs = ((try? RuleEngine.extractStringList(nextRule, from: content, context: context)) ?? [])
                .filter { !$0.isEmpty && !$0.lowercased().hasPrefix("javascript:") }
                .map { SourceFetcher.absoluteURL($0, against: baseURL) }
        }

        return Page(chapters: chapters, nextURLs: nextURLs)
    }

    private static func appendUnique(_ newChapters: [BookChapter], to chapters: inout [BookChapter], seen: inout Set<String>) {
        for chapter in newChapters where !seen.contains(chapter.url) {
            seen.insert(chapter.url)
            chapters.append(chapter)
        }
    }
}
