import Foundation
import BookSourceModel
import RuleEngine
import NetworkClient

/// Fetches and extracts a chapter's readable text, mirroring Legado's `BookContent.analyzeContent`
/// flow. `nextContentUrl` pagination follows the same three-way branch as `TocService` (0/1/2+).
public enum ContentService {
    /// - Parameter nextChapterUrl: The URL of the chapter *after* `chapter` in the book's own
    ///   table of contents, if known -- passed through so the `nextContentUrl` pagination loop below
    ///   can tell "this source's in-chapter-page-turn link" apart from "this source reused/mislabeled
    ///   its actual next-*chapter* link as the page-turn rule." Both read as the exact same thing to
    ///   `nextContentUrl` (a link to follow, `RuleEngine`-extracted the same way either way); real
    ///   book-source data (confirmed against a live-imported source in this app's own library, whose
    ///   `nextContentUrl` rule literally reads `text.下一章@href` -- "next *chapter*") shows sources
    ///   do this. Legado guards against exactly this in `LazyContentManager`/`BookContent`
    ///   (`nextUrl == nextChapterUrl` stops pagination rather than following it) -- without an
    ///   equivalent check here, a source like that would keep chaining through every remaining
    ///   chapter's content, appending the entire rest of the book into what's nominally one chapter.
    ///   `nil` (the default) skips the check for callers that don't have a chapter list in hand
    ///   (single-chapter previews, debug/validation tooling) -- those already can't reach this failure
    ///   mode by construction, since nothing about a lone chapter fetch even implies "next chapter."
    public static func fetchContent(
        source: BookSource,
        chapter: BookChapter,
        httpClient: HTTPClient,
        nextChapterUrl: String? = nil,
        book: [String: String] = [:]
    ) async throws -> ChapterContent {
        if source.isWebBook {
            return try await WebBookService.content(source: source, chapter: chapter, httpClient: httpClient, nextChapterUrl: nextChapterUrl)
        }
        let rule = source.ruleContent ?? ContentRule()

        guard let contentRule = rule.content, !contentRule.isEmpty else {
            return ChapterContent(text: chapter.url)
        }
        if chapter.isVolume {
            return ChapterContent(text: chapter.tag ?? chapter.title)
        }

        var chapterFields = chapter.jsFields
        chapterFields["nextChapterUrl"] = nextChapterUrl ?? ""
        func context(for response: HTTPResponse) -> RuleEvaluationContext {
            SourceFetcher.context(source: source, response: response, book: book, chapter: chapterFields)
        }

        let firstResponse = try await SourceFetcher.fetch(chapter.url, source: source, httpClient: httpClient, webJs: source.ruleContent?.webJs)
        let firstContent = try RuleContent.parse(body: firstResponse.body, baseURL: firstResponse.finalURL)
        let firstContext = context(for: firstResponse)

        var pageTexts = try extractPageText(contentRule: contentRule, content: firstContent, context: firstContext)
        // Pages already in the chapter -- by address (the chapter's own URL as well as where it
        // redirected to) and by text, so a 下一页 that leads back to a page already read doesn't add
        // its text a second time.
        var visitedPages: Set<String> = [ContentPageKey.key(chapter.url), ContentPageKey.key(firstResponse.finalURL)]
        var seenTexts: Set<String> = Set([ContentPageKey.signature(pageTexts)].compactMap { $0 })
        let nextChapterKey = nextChapterUrl.map(ContentPageKey.key)

        let firstNextURLs = try nextURLs(rule: rule, content: firstContent, baseURL: firstResponse.finalURL, context: firstContext)

        switch firstNextURLs.count {
        case 0:
            break

        case 1:
            var nextURL: String? = firstNextURLs[0]
            while let url = nextURL {
                let key = ContentPageKey.key(url)
                guard !visitedPages.contains(key), key != nextChapterKey else { break }
                visitedPages.insert(key)
                let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient, webJs: source.ruleContent?.webJs)
                visitedPages.insert(ContentPageKey.key(response.finalURL))
                let content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
                let pageContext = context(for: response)
                let texts = try extractPageText(contentRule: contentRule, content: content, context: pageContext)
                if let signature = ContentPageKey.signature(texts) {
                    // The same text again means the links went round in a circle: stop here.
                    guard seenTexts.insert(signature).inserted else { break }
                }
                pageTexts.append(contentsOf: texts)
                nextURL = try nextURLs(rule: rule, content: content, baseURL: response.finalURL, context: pageContext).first
            }

        default:
            var urls: [String] = []
            for url in firstNextURLs {
                let key = ContentPageKey.key(url)
                guard !visitedPages.contains(key), key != nextChapterKey else { continue }
                visitedPages.insert(key)
                urls.append(url)
            }
            var pagesByIndex: [Int: [String]] = [:]
            try await withThrowingTaskGroup(of: (Int, [String]).self) { group in
                for (offset, url) in urls.enumerated() {
                    group.addTask {
                        let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient, webJs: source.ruleContent?.webJs)
                        let content = try RuleContent.parse(body: response.body, baseURL: response.finalURL)
                        return (offset, try extractPageText(contentRule: contentRule, content: content, context: context(for: response)))
                    }
                }
                for try await (offset, texts) in group {
                    pagesByIndex[offset] = texts
                }
            }
            for offset in 0..<urls.count {
                let texts = pagesByIndex[offset] ?? []
                if let signature = ContentPageKey.signature(texts) {
                    guard seenTexts.insert(signature).inserted else { continue }
                }
                pageTexts.append(contentsOf: texts)
            }
        }

        var fullText = HTMLTextFormatter.splittingMergedParagraphs(pageTexts.joined(separator: "\n"))

        if let subRule = rule.subContent, !subRule.isEmpty,
           let sub = try? RuleEngine.extractString(subRule, from: firstContent, context: firstContext), !sub.isEmpty {
            if sub.lowercased().hasPrefix("http") {
                if let subResponse = try? await SourceFetcher.fetch(sub, source: source, httpClient: httpClient) {
                    fullText += "\n" + subResponse.body
                }
            } else {
                fullText += "\n" + sub
            }
        }

        if let replacePattern = rule.replaceRegex, !replacePattern.isEmpty {
            fullText = applyReplaceRegex(replacePattern, to: fullText)
        }

        let titleOverride: String? = {
            guard let titleRule = rule.title, !titleRule.isEmpty else { return nil }
            return try? RuleEngine.extractString(titleRule, from: firstContent, context: firstContext)
        }()

        return ChapterContent(text: fullText, titleOverride: titleOverride)
    }

    // MARK: - Helpers

    private static func extractPageText(contentRule: String, content: RuleContent, context: RuleEvaluationContext) throws -> [String] {
        try RuleEngine.extractStringList(contentRule, from: content, context: context)
            .map { looksLikeHTML($0) ? HTMLTextFormatter.plainText(from: $0, baseURL: context.baseURL) : $0 }
    }

    private static func looksLikeHTML(_ text: String) -> Bool {
        text.contains("<") && text.contains(">")
    }

    private static func nextURLs(rule: ContentRule, content: RuleContent, baseURL: String, context: RuleEvaluationContext) throws -> [String] {
        guard let nextRule = rule.nextContentUrl, !nextRule.isEmpty else { return [] }
        return try RuleEngine.extractStringList(nextRule, from: content, context: context)
            .filter { !$0.isEmpty }
            .map { SourceFetcher.absoluteURL($0, against: baseURL) }
    }

    /// `replaceRegex`'s real semantics (verified against `BookContent.kt`): it's evaluated through
    /// the *same* rule pipeline as every other field (`analyzeRule.getString(replaceRegex, ...)`),
    /// which is why real-world values are conventionally written with a leading `##` — an empty
    /// selector followed by the regex suffix, e.g. `"##广告文字.*"` or `"##pattern##replacement"`.
    /// The regex runs once against the whole (line-trimmed) chapter text, then every resulting
    /// line — including blank ones — gets a full-width double-space indent.
    private static func applyReplaceRegex(_ raw: String, to text: String) -> String {
        let (_, suffix) = RegexSuffixParser.extract(from: raw)
        guard let suffix else { return text }

        let trimmedJoined = text
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")

        let purified = RegexSuffixParser.apply(suffix, to: trimmedJoined)

        return purified
            .components(separatedBy: "\n")
            .map { "\u{3000}\u{3000}" + $0 }
            .joined(separator: "\n")
    }
}
