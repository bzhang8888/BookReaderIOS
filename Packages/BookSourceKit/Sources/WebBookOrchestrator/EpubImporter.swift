import Foundation
import SwiftSoup
import NetworkClient

/// Turns an .epub file into the same "list of plain-text chapters" shape `TxtChapterSplitter`
/// produces, so `LocalBookStore`/`LocalReaderView` handle EPUB imports exactly like TXT ones.
///
/// Chapter boundaries come from the book's own table of contents (EPUB 2 NCX, falling back to the
/// EPUB 3 nav document) laid over the spine's reading order:
/// - a spine file with one TOC entry is one chapter;
/// - a spine file with several `file.xhtml#anchor` entries is split at those anchors;
/// - a spine file with *no* TOC entry is usually a continuation of the previous chapter (long
///   chapters split across files) and gets appended to it -- unless it has its own h1-h3
///   heading, or it comes before the first TOC'd file (preface, title page), in which case it
///   becomes its own chapter.
/// Files with no text at all (cover images, blank separators) are dropped.
public enum EpubImporter {
    public struct ImportedBook: Equatable, Sendable {
        public var title: String?
        public var author: String?
        public var chapters: [TxtChapterSplitter.Chapter]
    }

    public enum ImportError: LocalizedError, Equatable {
        case notAnEpub
        case drmProtected
        case noReadableText

        public var errorDescription: String? {
            switch self {
            case .notAnEpub: return "这不是有效的 EPUB 文件（找不到书籍描述文件）"
            case .drmProtected: return "这本 EPUB 有 DRM 加密保护，无法导入"
            case .noReadableText: return "这本 EPUB 里没有可读的文字（可能全是图片）"
            }
        }
    }

    public static func parse(_ data: Data) throws -> ImportedBook {
        let zip: ZipReader
        do {
            zip = try ZipReader(data: data)
        } catch {
            throw ImportError.notAnEpub
        }
        if try isDRMProtected(zip) { throw ImportError.drmProtected }

        guard let opfPath = try rootFilePath(zip) else { throw ImportError.notAnEpub }
        let opfDirectory = directory(of: opfPath)
        let opf = try xmlDocument(zip, opfPath)

        let title = try firstText(opf, localName: "title")
        let author = try firstText(opf, localName: "creator")

        var manifest: [String: (href: String, mediaType: String, properties: String)] = [:]
        for item in try elements(opf, localName: "item") {
            let id = item.id()
            guard !id.isEmpty else { continue }
            manifest[id] = (
                href: resolve(attr(item, "href"), relativeTo: opfDirectory),
                mediaType: attr(item, "media-type").lowercased(),
                properties: attr(item, "properties")
            )
        }

        var spineFiles: [String] = []
        for itemref in try elements(opf, localName: "itemref") where attr(itemref, "linear").lowercased() != "no" {
            guard let item = manifest[attr(itemref, "idref")], isContentDocument(item.href, mediaType: item.mediaType) else {
                continue
            }
            if !spineFiles.contains(item.href) { spineFiles.append(item.href) }
        }

        let ncxPath = try elements(opf, localName: "spine").first.flatMap { manifest[attr($0, "toc")]?.href }
            ?? manifest.values.first { $0.mediaType == "application/x-dtbncx+xml" }?.href
        let navPath = manifest.values.first { $0.properties.split(separator: " ").contains("nav") }?.href

        var toc: [TocEntry] = []
        if let ncxPath {
            toc = (try? ncxEntries(zip, ncxPath)) ?? []
        }
        if toc.isEmpty, let navPath {
            toc = (try? navEntries(zip, navPath)) ?? []
        }
        let spineSet = Set(spineFiles)
        toc = toc.filter { spineSet.contains($0.file) }

        let chapters = try buildChapters(zip: zip, spineFiles: spineFiles, toc: toc)
        guard !chapters.isEmpty else { throw ImportError.noReadableText }
        return ImportedBook(title: title, author: author, chapters: chapters)
    }

    // MARK: - Chapters

    struct TocEntry: Equatable {
        var title: String
        var file: String
        var fragment: String?
    }

    private static func buildChapters(zip: ZipReader, spineFiles: [String], toc: [TocEntry]) throws -> [TxtChapterSplitter.Chapter] {
        var tocByFile: [String: [TocEntry]] = [:]
        for entry in toc { tocByFile[entry.file, default: []].append(entry) }
        let hasTOC = !toc.isEmpty

        var chapters: [TxtChapterSplitter.Chapter] = []
        func appendToLast(_ text: String) {
            guard !text.isEmpty else { return }
            if chapters.isEmpty {
                chapters.append(TxtChapterSplitter.Chapter(title: "前言", text: text))
            } else {
                chapters[chapters.count - 1].text += (chapters[chapters.count - 1].text.isEmpty ? "" : "\n") + text
            }
        }

        for (fileIndex, file) in spineFiles.enumerated() {
            guard let raw = try? zip.data(for: file) else { continue }
            let html = CharsetDetector.decodeAutodetectingBytes(raw)
            guard let doc = try? SwiftSoup.parse(html, "", Parser.xmlParser()) else { continue }
            let entries = tocByFile[file] ?? []
            let anchors = Set(entries.compactMap(\.fragment))
            let buckets = textBuckets(doc, anchors: anchors)

            if entries.isEmpty {
                let text = buckets.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
                guard !text.isEmpty else { continue }
                let heading = firstHeading(doc)
                if chapters.isEmpty || heading != nil || !hasTOC {
                    let fallback = chapters.isEmpty && hasTOC ? "前言" : "第\(fileIndex + 1)节"
                    chapters.append(TxtChapterSplitter.Chapter(title: heading ?? documentTitle(doc) ?? fallback, text: text))
                } else {
                    appendToLast(text)
                }
                continue
            }

            // Text before the first matched anchor belongs to the file's anchor-less TOC entry if
            // it has one; otherwise it's the tail end of the previous chapter.
            let preText = buckets.first { $0.anchor == nil }?.text ?? ""
            var preTextUsed = false
            for entry in entries {
                let text: String
                if let fragment = entry.fragment {
                    text = buckets.first { $0.anchor == fragment }?.text ?? ""
                } else if !preTextUsed {
                    text = preText
                    preTextUsed = true
                } else {
                    text = ""
                }
                if !text.isEmpty {
                    chapters.append(TxtChapterSplitter.Chapter(title: entry.title, text: text))
                }
            }
            if !preTextUsed { appendToLast(preText) }
        }
        return chapters.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    struct Bucket {
        var anchor: String?
        var text: String
    }

    private static let blockTags: Set<String> = [
        "p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "blockquote",
        "section", "article", "header", "footer", "aside", "pre", "tr", "table", "dt", "dd", "hr", "figure", "figcaption"
    ]
    private static let skippedTags: Set<String> = ["head", "script", "style", "title", "svg", "math"]

    /// Walks the document body in reading order collecting plain text, starting a new bucket each
    /// time an element whose id is one of `anchors` begins. Whitespace inside text nodes is
    /// collapsed (source line breaks in XHTML aren't meaningful); block elements produce the
    /// paragraph breaks instead.
    static func textBuckets(_ doc: Document, anchors: Set<String>) -> [Bucket] {
        let body: Element? = (try? elements(doc, localName: "body"))?.first
        let collector = TextCollector()
        collector.walk(body ?? doc, anchors: anchors)
        return collector.finish()
    }

    /// A class (not a closure capturing local vars) so appends mutate in place -- this runs over
    /// every text node of a whole novel, and the earlier closure + `buckets[i].text +=` version
    /// spent as long walking the tree as SwiftSoup spent parsing it.
    private final class TextCollector {
        private var buckets: [Bucket] = []
        private var anchor: String?
        private var lines: [String] = []
        private var line = String.UnicodeScalarView()
        private var pendingSpace = false

        func walk(_ node: Node, anchors: Set<String>) {
            if let text = node as? TextNode {
                append(text.getWholeText())
                return
            }
            guard let element = node as? Element else { return }
            let name = EpubImporter.fastLocalName(element)
            if EpubImporter.skippedTags.contains(name) { return }
            if !anchors.isEmpty {
                let id = element.id()
                if !id.isEmpty, anchors.contains(id) { startBucket(anchor: id) }
            }
            let isBlock = EpubImporter.blockTags.contains(name)
            if isBlock { breakLine() }
            for child in element.getChildNodes() { walk(child, anchors: anchors) }
            if isBlock { breakLine() }
        }

        func finish() -> [Bucket] {
            breakLine()
            buckets.append(Bucket(anchor: anchor, text: lines.joined(separator: "\n")))
            return buckets
        }

        private func append(_ text: String) {
            for scalar in text.unicodeScalars {
                if Self.isSpace(scalar) {
                    // Leading whitespace is dropped and trailing whitespace never written, so
                    // every finished line comes out already trimmed.
                    if !line.isEmpty { pendingSpace = true }
                } else {
                    if pendingSpace { line.append(" "); pendingSpace = false }
                    line.append(scalar)
                }
            }
        }

        private func breakLine() {
            if !line.isEmpty {
                lines.append(String(line))
                line = String.UnicodeScalarView()
            }
            pendingSpace = false
        }

        private func startBucket(anchor newAnchor: String) {
            breakLine()
            buckets.append(Bucket(anchor: anchor, text: lines.joined(separator: "\n")))
            lines = []
            anchor = newAnchor
        }

        private static func isSpace(_ scalar: Unicode.Scalar) -> Bool {
            if scalar.value < 0x80 { return scalar.value == 0x20 || (0x09...0x0D).contains(scalar.value) }
            return scalar.properties.isWhitespace
        }
    }

    /// `localName` without the lowercase/prefix-strip work for the common case of a plain
    /// lowercase tag name, which is nearly every element in real XHTML.
    static func fastLocalName(_ element: Element) -> String {
        let raw = element.tagName()
        if raw.utf8.contains(where: { $0 == 0x3A || (0x41...0x5A).contains($0) }) { return localName(element) }
        return raw
    }

    // MARK: - TOC

    private static func ncxEntries(_ zip: ZipReader, _ path: String) throws -> [TocEntry] {
        let doc = try xmlDocument(zip, path)
        let base = directory(of: path)
        var entries: [TocEntry] = []
        // `getAllElements` is document (pre-)order, so nested navPoints come out in reading order.
        for navPoint in try elements(doc, localName: "navpoint") {
            let children = navPoint.children().array()
            guard let content = children.first(where: { localName($0) == "content" }) else { continue }
            let label = children.first { localName($0) == "navlabel" }
                .flatMap { try? $0.text() }?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            entries.append(tocEntry(title: label, href: attr(content, "src"), base: base))
        }
        return entries
    }

    private static func navEntries(_ zip: ZipReader, _ path: String) throws -> [TocEntry] {
        let doc = try xmlDocument(zip, path)
        let base = directory(of: path)
        let navs = try elements(doc, localName: "nav")
        guard let tocNav = navs.first(where: { attr($0, "epub:type") == "toc" || attr($0, "type") == "toc" }) ?? navs.first else {
            return []
        }
        return try elements(tocNav, localName: "a").compactMap { link in
            let href = attr(link, "href")
            guard !href.isEmpty else { return nil }
            let title = ((try? link.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return tocEntry(title: title, href: href, base: base)
        }
    }

    private static func tocEntry(title: String, href: String, base: String) -> TocEntry {
        let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let fragment = parts.count > 1 && !parts[1].isEmpty ? String(parts[1]).removingPercentEncoding ?? String(parts[1]) : nil
        return TocEntry(title: title, file: resolve(String(parts[0]), relativeTo: base), fragment: fragment)
    }

    // MARK: - Helpers

    private static func rootFilePath(_ zip: ZipReader) throws -> String? {
        if let container = try? xmlDocument(zip, "META-INF/container.xml"),
           let rootfile = try elements(container, localName: "rootfile").first {
            let path = attr(rootfile, "full-path")
            if !path.isEmpty { return path }
        }
        // Malformed container: fall back to the first .opf anywhere in the archive.
        return zip.entries.first { $0.name.lowercased().hasSuffix(".opf") }?.name
    }

    /// `encryption.xml` is also used for font obfuscation (harmless, fonts don't matter for
    /// plain-text import); only encrypted *content* documents mean real DRM.
    private static func isDRMProtected(_ zip: ZipReader) throws -> Bool {
        guard zip.contains("META-INF/encryption.xml"),
              let doc = try? xmlDocument(zip, "META-INF/encryption.xml") else { return false }
        let fontExtensions = ["ttf", "otf", "woff", "woff2"]
        return try elements(doc, localName: "cipherreference").contains { reference in
            let uri = attr(reference, "URI").lowercased()
            return !fontExtensions.contains { uri.hasSuffix(".\($0)") }
        }
    }

    private static func xmlDocument(_ zip: ZipReader, _ path: String) throws -> Document {
        let text = CharsetDetector.decodeAutodetectingBytes(try zip.data(for: path))
        return try SwiftSoup.parse(text, "", Parser.xmlParser())
    }

    private static func isContentDocument(_ href: String, mediaType: String) -> Bool {
        if mediaType == "application/xhtml+xml" || mediaType == "text/html" { return true }
        let lower = href.lowercased()
        return lower.hasSuffix(".xhtml") || lower.hasSuffix(".html") || lower.hasSuffix(".htm")
    }

    /// Element name without any namespace prefix, lowercased -- the XML parser keeps `dc:title`,
    /// `opf:item`, `navPoint` exactly as written, so matching on the local name sidesteps both
    /// prefixes and case.
    static func localName(_ element: Element) -> String {
        let name = element.tagName().lowercased()
        if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]) }
        return name
    }

    private static func elements(_ root: Element, localName name: String) throws -> [Element] {
        try root.getAllElements().array().filter { localName($0) == name }
    }

    private static func attr(_ element: Element, _ key: String) -> String {
        (try? element.attr(key)) ?? ""
    }

    private static func firstText(_ root: Element, localName name: String) throws -> String? {
        guard let element = try elements(root, localName: name).first,
              let text = try? element.text(), !text.isEmpty else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstHeading(_ doc: Document) -> String? {
        guard let all = try? doc.getAllElements().array() else { return nil }
        for element in all where ["h1", "h2", "h3"].contains(localName(element)) {
            if let text = try? element.text(), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func documentTitle(_ doc: Document) -> String? {
        guard let title = try? elements(doc, localName: "title").first,
              let text = try? title.text() else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func directory(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/") else { return "" }
        return String(path[...slash])
    }

    /// Resolves an href from a manifest/TOC (relative to the file that contains it, possibly
    /// percent-encoded, possibly with `../`) to the archive path ZIP entries use.
    static func resolve(_ href: String, relativeTo base: String) -> String {
        let withoutFragment = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? href
        let decoded = withoutFragment.removingPercentEncoding ?? withoutFragment
        let combined = decoded.hasPrefix("/") ? String(decoded.dropFirst()) : base + decoded
        var parts: [Substring] = []
        for part in combined.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { if !parts.isEmpty { parts.removeLast() }; continue }
            parts.append(part)
        }
        return parts.joined(separator: "/")
    }
}
