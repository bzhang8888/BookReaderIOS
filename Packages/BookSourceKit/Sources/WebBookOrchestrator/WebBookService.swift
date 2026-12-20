import Foundation
import BookSourceModel
import NetworkClient

/// The detail/toc/content steps for a 网页转书 source (`BookSource.isWebBook`): the pages are
/// fetched like any other (so Cloudflare handling, cookies and the source's User-Agent apply)
/// and read by `WebBookDetector` instead of rules.
enum WebBookService {
    enum WebBookError: Error, CustomStringConvertible {
        case noChapters(String)
        case noContent(String)

        var description: String {
            switch self {
            case .noChapters(let url): return "这个网页里没有识别到章节目录：\(url)"
            case .noContent(let url): return "这一章没有识别到正文：\(url)"
            }
        }
    }

    /// How many pages a split toc / chapter may span before we stop following "下一页".
    static let maxTocPages = 80
    static let maxContentPages = 20

    static func bookInfo(source: BookSource, bookURL: String, httpClient: HTTPClient) async throws -> BookInfo {
        let response = try await SourceFetcher.fetch(bookURL, source: source, httpClient: httpClient)
        let details = WebBookDetector.bookDetails(html: response.body, baseURL: response.finalURL)
        return BookInfo(
            name: details.name, author: details.author, intro: details.intro, kind: details.kind,
            lastChapter: details.lastChapter, coverUrl: details.coverUrl,
            tocUrl: details.tocUrl == response.finalURL ? bookURL : details.tocUrl
        )
    }

    static func chapters(source: BookSource, tocURL: String, httpClient: HTTPClient) async throws -> [BookChapter] {
        var found: [WebBookDetector.Chapter] = []
        var seen = Set<String>()
        var visited = Set<String>()
        var next: String? = tocURL
        while let url = next, !visited.contains(url), visited.count < maxTocPages {
            visited.insert(url)
            let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient)
            visited.insert(response.finalURL)
            let page = WebBookDetector.tocPage(html: response.body, baseURL: response.finalURL)
            for chapter in page.chapters where seen.insert(chapter.url).inserted {
                found.append(chapter)
            }
            // A page that adds nothing new means the "下一页" link isn't the toc's own.
            if page.chapters.isEmpty && !found.isEmpty { break }
            next = page.nextPageURL
        }
        guard !found.isEmpty else { throw WebBookError.noChapters(tocURL) }
        return found.enumerated().map { BookChapter(index: $0.offset, title: $0.element.title, url: $0.element.url) }
    }

    static func content(source: BookSource, chapter: BookChapter, httpClient: HTTPClient, nextChapterUrl: String?) async throws -> ChapterContent {
        var texts: [String] = []
        var visited = Set<String>()
        var next: String? = chapter.url
        while let url = next, !visited.contains(url), url != nextChapterUrl, visited.count < maxContentPages {
            visited.insert(url)
            let response = try await SourceFetcher.fetch(url, source: source, httpClient: httpClient)
            visited.insert(response.finalURL)
            let page = WebBookDetector.contentPage(html: response.body, baseURL: response.finalURL)
            if !page.text.isEmpty { texts.append(page.text) }
            next = page.nextPageURL
        }
        var lines = texts.joined(separator: "\n").components(separatedBy: "\n")
        // The chapter heading often opens the text again (sometimes twice) -- the reader shows
        // the title already.
        let heading = chapter.title.replacingOccurrences(of: " ", with: "")
        while let first = lines.first, lines.count > 1 {
            let compact = first.replacingOccurrences(of: " ", with: "")
            guard compact == heading || (compact.count <= 40 && WebBookDetector.isChapterTitle(compact) && compact.hasPrefix(heading.prefix(4))) else { break }
            lines.removeFirst()
        }
        let text = lines.joined(separator: "\n")
        guard !text.isEmpty else { throw WebBookError.noContent(chapter.url) }
        return ChapterContent(text: text)
    }
}
