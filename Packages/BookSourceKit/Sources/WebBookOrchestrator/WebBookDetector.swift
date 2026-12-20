import Foundation
import SwiftSoup
import BookSourceModel
import RuleEngine

/// 网页转书: turns an ordinary novel website into a book without any source rules, by
/// recognising the shapes such sites share -- a table of contents is the block with the most
/// chapter-looking links, a chapter's text is the block with the most prose and the fewest
/// links, book details sit in `og:novel:*` meta tags or "作者：" lines.
public enum WebBookDetector {
    public struct Chapter: Equatable {
        public var title: String
        public var url: String
    }

    public struct TocPage: Equatable {
        public var chapters: [Chapter]
        /// The toc's own next page, for sites that split the list over several pages.
        public var nextPageURL: String?
    }

    public struct ContentPage: Equatable {
        public var title: String?
        public var text: String
        /// The same chapter's next page ("下一页", `123_2.html`), not the next chapter.
        public var nextPageURL: String?
    }

    public struct BookDetails: Equatable {
        public var name: String?
        public var author: String?
        public var intro: String?
        public var coverUrl: String?
        public var kind: String?
        public var lastChapter: String?
        /// Where the chapter list is: this page itself, or the page its "目录" link points to.
        public var tocUrl: String
    }

    /// What the page in the browser is, for "转为书籍".
    public enum PageKind: Equatable {
        /// A book's detail or contents page: the book lives at this URL.
        case book(url: String)
        /// A chapter: the book's contents are at `tocUrl`.
        case chapter(tocUrl: String)
        /// Nothing book-like here (a search result list, a home page, ...).
        case unknown
    }

    // MARK: - Page kind

    public static func classify(html: String, url: String) -> PageKind {
        guard let document = try? SwiftSoup.parse(html, url) else { return .unknown }
        let listed = chapterLinks(in: document, baseURL: url).count
        if listed >= 8 || (listed >= 3 && tocLooksLikeBookPage(document)) { return .book(url: url) }
        // Read the links and metadata before `contentPage` strips navigation out of the page.
        let toc = tocLink(in: document, baseURL: url, excluding: url)
        let looksLikeBook = bookName(in: document) != nil && tocLooksLikeBookPage(document)
        let content = contentPage(in: document, baseURL: url)
        if let toc, content.text.count >= 300 { return .chapter(tocUrl: toc) }
        if toc != nil, looksLikeBook { return .book(url: url) }
        return .unknown
    }

    /// A detail page without the list inline still counts as a book page when it carries the
    /// usual book metadata.
    private static func tocLooksLikeBookPage(_ document: Document) -> Bool {
        let meta = (try? document.select("meta[property^='og:novel']").array()) ?? []
        if !meta.isEmpty { return true }
        let text = (try? document.body()?.text()) ?? ""
        return text.range(of: #"作\s*者\s*[：:]"#, options: .regularExpression) != nil
    }

    // MARK: - Table of contents

    public static func tocPage(html: String, baseURL: String) -> TocPage {
        guard let document = try? SwiftSoup.parse(html, baseURL) else { return TocPage(chapters: [], nextPageURL: nil) }
        return TocPage(chapters: chapterLinks(in: document, baseURL: baseURL), nextPageURL: tocNextPage(in: document, baseURL: baseURL))
    }

    /// `第12章`, `12.`, `012、`, `Chapter 3`, `序章`/`楔子`/`番外`...
    static let chapterTitlePattern = try! NSRegularExpression(
        pattern: #"^\s*(?:正文\s*)?(?:第\s*[0-9０-９零〇一二两三四五六七八九十百千万]+\s*[章节節回卷集部篇话話幕]|[0-9０-９]{1,5}\s*[、.．:：\s_-]|chapter\s*\d+|序\s*[章言]|楔子|引子|前言|番外|尾声|后记|後記|终章|完本感言|上架感言)"#,
        options: [.caseInsensitive]
    )

    static func isChapterTitle(_ text: String) -> Bool {
        let range = NSRange(text.startIndex..., in: text)
        return chapterTitlePattern.firstMatch(in: text, range: range) != nil
    }

    private static func sameSite(_ a: String, _ b: String) -> Bool {
        func base(_ url: String) -> String {
            var host = URL(string: url)?.host?.lowercased() ?? ""
            for prefix in ["www.", "m.", "wap.", "mobile."] where host.hasPrefix(prefix) { host.removeFirst(prefix.count) }
            return host
        }
        let x = base(a), y = base(b)
        return !x.isEmpty && (x == y || x.hasSuffix("." + y) || y.hasSuffix("." + x))
    }

    /// The chapter list: links grouped by the kind of block they sit in (tag + class, so a list
    /// split into volume blocks stays one list), the group with the most chapter-like titles wins.
    static func chapterLinks(in document: Document, baseURL: String) -> [Chapter] {
        guard let links = try? document.select("a[href]").array() else { return [] }
        var groups: [String: [Chapter]] = [:]
        /// Which container element each grouped link sat in (parallel to `groups`).
        var containers: [String: [ObjectIdentifier]] = [:]
        var order: [String] = []
        var chapterLike: [String: Int] = [:]
        for link in links {
            let title = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 60 else { continue }
            let href = ((try? link.attr("href")) ?? "").trimmingCharacters(in: .whitespaces)
            guard !href.isEmpty, !href.hasPrefix("#"), !href.lowercased().hasPrefix("javascript") else { continue }
            let url = (try? link.absUrl("href")) ?? ""
            guard !url.isEmpty, sameSite(url, baseURL) else { continue }
            let (key, container) = containerKey(for: link)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(Chapter(title: title, url: url))
            containers[key, default: []].append(container)
            if isChapterTitle(title) { chapterLike[key, default: 0] += 1 }
        }
        var bestKey: String?
        var bestScore = 0
        for key in order {
            let total = groups[key]?.count ?? 0
            let liked = chapterLike[key] ?? 0
            guard liked >= 3, Double(liked) / Double(max(total, 1)) >= 0.4 else { continue }
            if liked > bestScore { bestScore = liked; bestKey = key }
        }
        guard let bestKey, var raw = groups[bestKey] else { return [] }
        raw = droppingLatestContainer(raw, containers: containers[bestKey] ?? [])

        // A "最新章节" block before the full list repeats the newest chapters: keep each URL's
        // last appearance, so the list stays in reading order.
        var lastIndex: [String: Int] = [:]
        for (i, chapter) in raw.enumerated() { lastIndex[chapter.url] = i }
        var chapters = raw.enumerated().filter { lastIndex[$0.element.url] == $0.offset }.map(\.element)
        // Navigation links that slipped in ("首页", "加入书架"...) aren't chapter-like and sit at
        // the edges: trim non-chapter titles off both ends.
        while let first = chapters.first, !isChapterTitle(first.title), chapters.count > 1 { chapters.removeFirst() }
        while let last = chapters.last, !isChapterTitle(last.title), chapters.count > 1 { chapters.removeLast() }
        chapters = droppingLatestBlock(chapters)
        if isDescending(chapters) { chapters.reverse() }
        return chapters
    }

    /// Lists that open with the newest few chapters (236, 235, 234 ...) before the real list
    /// starting again from chapter 1: drop that leading block.
    private static func droppingLatestBlock(_ chapters: [Chapter]) -> [Chapter] {
        let numbers = chapters.map { chapterNumber($0.title) }
        var end = 0
        while end + 1 < numbers.count, let a = numbers[end], let b = numbers[end + 1], b < a { end += 1 }
        // `end` is where the descending run stops; the real list must climb on from there.
        guard end >= 2, end + 2 < numbers.count,
              let start = numbers[end], let next = numbers[end + 1], let after = numbers[end + 2],
              next > start, after > next else { return chapters }
        return Array(chapters[end...])
    }

    private static func containerKey(for link: Element) -> (String, ObjectIdentifier) {
        var node: Element? = link.parent()
        let containers: Set<String> = ["ul", "ol", "dl", "div", "section", "table", "tbody", "article", "nav", "p", "td"]
        while let current = node, !containers.contains(current.tagName().lowercased()) {
            node = current.parent()
        }
        guard let container = node else { return ("root", ObjectIdentifier(link)) }
        let classes = ((try? container.className()) ?? "").split(separator: " ").sorted().joined(separator: ".")
        let parentTag = container.parent()?.tagName() ?? ""
        return ("\(parentTag)>\(container.tagName()).\(classes)", ObjectIdentifier(container))
    }

    /// A "最新章节" box styled like the real list sits in its own container ahead of it: when the
    /// first container is small and its chapters number well above the rest, it goes. (Volume
    /// blocks survive: the first volume numbers lowest.)
    private static func droppingLatestContainer(_ chapters: [Chapter], containers: [ObjectIdentifier]) -> [Chapter] {
        guard chapters.count == containers.count, let first = containers.first else { return chapters }
        let firstCount = containers.prefix { $0 == first }.count
        guard firstCount < chapters.count, firstCount <= 20, chapters.count - firstCount >= firstCount else { return chapters }
        let head = chapters.prefix(firstCount).compactMap { chapterNumber($0.title) }
        let rest = chapters.dropFirst(firstCount).compactMap { chapterNumber($0.title) }.sorted()
        guard !head.isEmpty, !rest.isEmpty else { return chapters }
        let median = rest[rest.count / 2]
        let headMin = head.min()!
        return headMin > median ? Array(chapters.dropFirst(firstCount)) : chapters
    }

    private static let numberPattern = try! NSRegularExpression(pattern: #"第\s*([0-9０-９零〇一二两三四五六七八九十百千万]+)|^\s*([0-9]{1,5})"#)

    private static func chapterNumber(_ title: String) -> Int? {
        guard let match = numberPattern.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) else { return nil }
        for group in 1...2 {
            if let range = Range(match.range(at: group), in: title) {
                let text = String(title[range])
                return Int(text) ?? ChineseNumber.toInt(text)
            }
        }
        return nil
    }

    /// Newest-first lists: most consecutive numbered titles go down.
    private static func isDescending(_ chapters: [Chapter]) -> Bool {
        let numbers = chapters.compactMap { chapterNumber($0.title) }
        guard numbers.count >= 3 else { return false }
        var down = 0, up = 0
        for (a, b) in zip(numbers, numbers.dropFirst()) {
            if b < a { down += 1 } else if b > a { up += 1 }
        }
        return down > up * 2
    }

    private static func tocNextPage(in document: Document, baseURL: String) -> String? {
        for link in (try? document.select("a[href]").array()) ?? [] {
            let text = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.range(of: #"^(下一页|下页|下一頁)\s*[>》→]*$"#, options: .regularExpression) != nil else { continue }
            let url = (try? link.absUrl("href")) ?? ""
            if !url.isEmpty, url != baseURL, sameSite(url, baseURL) { return url }
        }
        return nil
    }

    /// The link to the full chapter list from a detail or chapter page.
    static func tocLink(in document: Document, baseURL: String, excluding current: String) -> String? {
        let strong = #"^(?:返回|查看|全部|完整|点击|进入)?\s*(?:章节)?目\s*录|^全部章节|^查看全部章节|^章节列表|^返回书页|^书页$"#
        // "点击阅读"-style buttons lead to the list on many CMS sites -- but on others to chapter 1,
        // so they only count when the target looks like a directory.
        let weak = #"^(?:点击|开始|立即|马上|在线)阅读$|^阅读本书$"#
        var fallback: String?
        for link in (try? document.select("a[href]").array()) ?? [] {
            let text = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count <= 10 else { continue }
            let url = (try? link.absUrl("href")) ?? ""
            guard !url.isEmpty, url != current, !url.hasSuffix("#"), !url.lowercased().hasPrefix("javascript"), sameSite(url, baseURL) else { continue }
            if text.range(of: strong, options: .regularExpression) != nil { return url }
            if fallback == nil, text.range(of: weak, options: .regularExpression) != nil,
               url.hasSuffix("/") || url.range(of: #"(index|list|mulu|catalog)[^/]*$"#, options: [.regularExpression, .caseInsensitive]) != nil {
                fallback = url
            }
        }
        return fallback
    }

    // MARK: - Chapter text

    public static func contentPage(html: String, baseURL: String) -> ContentPage {
        guard let document = try? SwiftSoup.parse(html, baseURL) else { return ContentPage(title: nil, text: "", nextPageURL: nil) }
        return contentPage(in: document, baseURL: baseURL)
    }

    static func contentPage(in document: Document, baseURL: String) -> ContentPage {
        let title = ((try? document.select("h1").first()?.text()) ?? nil)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextPage = contentNextPage(in: document, baseURL: baseURL)
        _ = try? document.select("script, style, noscript, iframe, header, footer, nav, aside, form, select, button, input, textarea, svg").remove()
        guard let body = document.body() else { return ContentPage(title: title, text: "", nextPageURL: nextPage) }

        var best: Element?
        var bestScore = 0
        for element in (try? body.select("div, article, section, td, p, main").array()) ?? [] {
            let score = proseScore(element)
            if score > bestScore { bestScore = score; best = element }
        }
        guard let best else { return ContentPage(title: title, text: "", nextPageURL: nextPage) }
        var lines: [String] = []
        collectLines(best, into: &lines)
        let cleaned = lines
            .map { removingInlinePromo($0.replacingOccurrences(of: "\u{00A0}", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.isEmpty && !isJunkLine($0) }
        var text = cleaned.joined(separator: "\n")
        // The chapter's own heading often opens the text too.
        if let title, !title.isEmpty, let first = cleaned.first, first == title {
            text = cleaned.dropFirst().joined(separator: "\n")
        }
        return ContentPage(title: title, text: text, nextPageURL: nextPage)
    }

    /// Prose directly inside an element: its own text nodes plus its `<p>` children, minus link
    /// text -- so the block holding the chapter beats both its wrapper and the sidebar.
    private static func proseScore(_ element: Element) -> Int {
        var length = 0
        for node in element.getChildNodes() {
            if let text = node as? TextNode {
                length += text.text().trimmingCharacters(in: .whitespacesAndNewlines).count
            } else if let child = node as? Element {
                let tag = child.tagName().lowercased()
                if tag == "p" || tag == "span" || tag == "font" {
                    let linkText = ((try? child.select("a").text()) ?? "").count
                    length += max(0, ((try? child.text()) ?? "").count - linkText)
                }
            }
        }
        let linkText = ((try? element.select("a").text()) ?? "").count
        return length - linkText * 2
    }

    /// The element's text as lines: `<br>` and block elements break lines.
    private static func collectLines(_ element: Element, into lines: inout [String]) {
        var current = ""
        func flush() {
            if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append(current) }
            current = ""
        }
        func walk(_ node: Node) {
            if let text = node as? TextNode {
                current += text.text()
            } else if let child = node as? Element {
                let tag = child.tagName().lowercased()
                if tag == "br" { flush(); return }
                if tag == "a" { return }
                let block = ["p", "div", "li", "h1", "h2", "h3", "h4", "section", "article", "blockquote", "dd", "dt", "tr"].contains(tag)
                if block { flush() }
                for grandchild in child.getChildNodes() { walk(grandchild) }
                if block { flush() }
            }
        }
        for node in element.getChildNodes() { walk(node) }
        flush()
    }

    /// Boilerplate that marks a whole line as site promotion wherever it appears.
    private static let strongJunk = try! NSRegularExpression(
        pattern: #"([a-z0-9-]+\.(com|net|org|cc|la|info|top|xyz|me|tw|cn|vip|io|co|us|so|ws|biz)\b|https?://|首发域名|记住本站|请记住本|本站已开通|手机版阅读|手机阅读网址|CTRL\s*\+\s*D|收藏夹|推荐各位书友|一秒记住|天才一秒|无弹窗|最快更新|最新章节请|章节错误|点此举报|报错章节)"#,
        options: [.caseInsensitive]
    )

    /// Words that give a *short* line away as navigation or an ad.
    private static let weakJunk = try! NSRegularExpression(
        pattern: #"(本章未完|点击下一页|请点击下一页|下一页继续|请收藏|收藏本站|加入书签|手机阅读|笔趣阁|推荐阅读|上一章|下一章|上一页|下一页|返回目录|章节目录|本站|广告|^\(?第\s*\d+\s*/\s*\d+\s*页\)?$)"#,
        options: [.caseInsensitive]
    )

    /// `(去读书 www.site.net)` and the like, inside an otherwise real paragraph.
    private static let inlinePromo = try! NSRegularExpression(
        pattern: #"[(（\[【][^()（）\[\]【】]{0,20}(www\.|https?://|\.com|\.net|\.org)[^()（）\[\]【】]{0,30}[)）\]】]|\s*[(（]\s*第\s*\d+\s*/\s*\d+\s*页\s*[)）]"#,
        options: [.caseInsensitive]
    )

    /// Site boilerplate mixed into chapter text. Real prose that happens to mention a word
    /// survives: weak signals only drop short lines.
    static func isJunkLine(_ line: String) -> Bool {
        let range = NSRange(line.startIndex..., in: line)
        if line.count <= 120, strongJunk.firstMatch(in: line, range: range) != nil { return true }
        if line.count <= 60, weakJunk.firstMatch(in: line, range: range) != nil { return true }
        return false
    }

    static func removingInlinePromo(_ line: String) -> String {
        inlinePromo.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func contentNextPage(in document: Document, baseURL: String) -> String? {
        let current = baseURL.replacingOccurrences(of: #"(_\d+)?\.(s?html?|php)$"#, with: "", options: .regularExpression)
        for link in (try? document.select("a[href]").array()) ?? [] {
            let text = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let url = (try? link.absUrl("href")) ?? ""
            guard !url.isEmpty, url != baseURL, sameSite(url, baseURL) else { continue }
            if text.range(of: #"^(下一页|下页|下一頁|继续阅读)\s*[>》→]*$"#, options: .regularExpression) != nil { return url }
            // Some sites label the in-chapter page turn "下一章"; `123.html` -> `123_2.html` gives it away.
            if text.hasPrefix("下一章"), url.range(of: NSRegularExpression.escapedPattern(for: current) + #"_\d+\.(s?html?|php)$"#, options: .regularExpression) != nil {
                return url
            }
        }
        return nil
    }

    // MARK: - Book details

    public static func bookDetails(html: String, baseURL: String) -> BookDetails {
        guard let document = try? SwiftSoup.parse(html, baseURL) else { return BookDetails(tocUrl: baseURL) }
        func meta(_ property: String) -> String? {
            let value = ((try? document.select("meta[property='\(property)'], meta[name='\(property)']").first()?.attr("content")) ?? nil)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (value?.isEmpty ?? true) ? nil : value
        }
        // "作者：某某" inside one element's own text (the page's joined text runs blocks together).
        func labelled(_ label: String) -> String? {
            for element in (try? document.select("p, span, div, dd, dt, li, td, em, a, h2, h3, h4").array()) ?? [] {
                let own = element.ownText().trimmingCharacters(in: .whitespacesAndNewlines)
                guard let match = own.range(of: label + #"\s*[：:]\s*"#, options: .regularExpression) else { continue }
                var value = String(own[match.upperBound...]).trimmingCharacters(in: .whitespaces)
                if value.isEmpty { value = ((try? element.select("a").first()?.text()) ?? nil) ?? "" }
                value = String(value.prefix { !$0.isWhitespace && $0 != "|" && $0 != "/" && $0 != "　" })
                if !value.isEmpty, value.count <= 30 { return value }
            }
            return nil
        }

        let name = meta("og:novel:book_name") ?? bookName(in: document)
        let author = meta("og:novel:author") ?? labelled(#"作\s*者"#)
        let intro = meta("og:description") ?? meta("description")
            ?? ((try? document.select("#intro, .intro, #bookintro, .book-intro, .desc, .description").first()?.text()) ?? nil)
        let cover = meta("og:image") ?? ((try? document.select("#fmimg img, .cover img, .book-img img").first()?.absUrl("src")) ?? nil)
        // A page listing only the latest few chapters points elsewhere for the full list.
        let listed = chapterLinks(in: document, baseURL: baseURL).count
        let link = tocLink(in: document, baseURL: baseURL, excluding: baseURL)
        let toc = listed >= 30 ? baseURL : (link ?? baseURL)
        return BookDetails(
            name: name, author: author, intro: intro, coverUrl: cover,
            kind: meta("og:novel:category"),
            lastChapter: meta("og:novel:latest_chapter_name") ?? meta("og:novel:lastest_chapter_name"),
            tocUrl: toc
        )
    }

    /// The book's name: `og:novel:book_name`, else the page heading, else the title tag with the
    /// usual site suffixes ("_最新章节_某某网") cut off.
    static func bookName(in document: Document) -> String? {
        if let value = (try? document.select("meta[property='og:novel:book_name']").first()?.attr("content")) ?? nil, !value.isEmpty {
            return value
        }
        if let h1 = (try? document.select("h1").first()?.text()) ?? nil {
            let trimmed = h1.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, trimmed.count <= 40, !isChapterTitle(trimmed) { return trimmed }
        }
        let title = (try? document.title()) ?? ""
        let cut = title.components(separatedBy: CharacterSet(charactersIn: "_-|–—,，")).first?
            .replacingOccurrences(of: #"(最新章节|全文阅读|全文免费阅读|无弹窗|在线阅读|小说|txt下载|章节目录).*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (cut?.isEmpty ?? true) ? nil : cut
    }
}

extension BookSource {
    /// Marker on the source URL of a 网页转书 source (`https://site#网页转书`).
    public static let webBookMarker = "#网页转书"

    /// A 网页转书 source: its books are read by `WebBookDetector`, not by rules.
    public var isWebBook: Bool { bookSourceUrl.hasSuffix(Self.webBookMarker) }

    /// The 网页转书 source for the site `pageURL` belongs to.
    public static func webBook(forPage pageURL: String, siteName: String?, userAgent: String) -> BookSource? {
        guard let components = URLComponents(string: pageURL), let scheme = components.scheme, let host = components.host else { return nil }
        let origin = "\(scheme)://\(host)" + (components.port.map { ":\($0)" } ?? "")
        var source = BookSource(bookSourceUrl: origin + webBookMarker, bookSourceName: (siteName?.isEmpty == false ? siteName! : host) + "（网页）")
        source.bookSourceGroup = "网页转书"
        source.enabledExplore = false
        let header = ["User-Agent": userAgent]
        source.header = (try? JSONSerialization.data(withJSONObject: header)).flatMap { String(data: $0, encoding: .utf8) }
        source.bookSourceComment = "在内置浏览器里「转为书籍」时自动创建，目录和正文由拾光自动识别。"
        return source
    }
}
