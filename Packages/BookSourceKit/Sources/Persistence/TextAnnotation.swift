import Foundation

/// 划线颜色 -- the same five Readest / Legado offer.
public enum AnnotationColor: String, Codable, CaseIterable, Identifiable, Sendable {
    case yellow, green, blue, pink, purple

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .yellow: return "黄"
        case .green: return "绿"
        case .blue: return "蓝"
        case .pink: return "粉"
        case .purple: return "紫"
        }
    }

    /// `RRGGBB`. A highlight is drawn as a translucent wash of it, an underline in full.
    public var hex: String {
        switch self {
        case .yellow: return "F2A600"
        case .green: return "00B894"
        case .blue: return "257DE0"
        case .pink: return "EE7FAC"
        case .purple: return "6A4CE2"
        }
    }
}

/// A 划线 (highlight or underline) on a passage of a chapter, optionally with a 笔记. Anchored by
/// where the passage starts in the chapter's text plus the passage itself, so it's found again
/// when the chapter text shifts a little (re-fetched, a 净化 rule changed) -- see `AnnotationAnchor`.
public struct TextAnnotation: Codable, Equatable, Identifiable, Sendable {
    public enum Style: String, Codable, CaseIterable, Identifiable, Sendable {
        case highlight, underline
        public var id: String { rawValue }
        public var displayName: String { self == .highlight ? "高亮" : "下划线" }
    }

    public var id: String
    /// `ShelfBook.bookUrl` -- the same key bookmarks use.
    public var bookKey: String
    public var bookTitle: String
    public var bookAuthor: String
    public var chapterIndex: Int
    public var chapterTitle: String
    /// UTF-16 offset of the passage in the chapter's text.
    public var startOffset: Int
    public var text: String
    public var style: Style
    public var color: AnnotationColor
    public var note: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString, bookKey: String, bookTitle: String, bookAuthor: String = "",
        chapterIndex: Int, chapterTitle: String, startOffset: Int, text: String,
        style: Style = .highlight, color: AnnotationColor = .yellow, note: String? = nil,
        createdAt: Date = Date(), updatedAt: Date? = nil
    ) {
        self.id = id
        self.bookKey = bookKey
        self.bookTitle = bookTitle
        self.bookAuthor = bookAuthor
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.startOffset = startOffset
        self.text = text
        self.style = style
        self.color = color
        self.note = note
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }

    public var hasNote: Bool {
        !(note ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Searches the passage, the note and the chapter title.
    public func matches(keyword: String) -> Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return text.localizedCaseInsensitiveContains(trimmed)
            || chapterTitle.localizedCaseInsensitiveContains(trimmed)
            || (note?.localizedCaseInsensitiveContains(trimmed) ?? false)
    }

    /// Reading order: by chapter, then by position in it.
    public static func readingOrder(_ lhs: TextAnnotation, _ rhs: TextAnnotation) -> Bool {
        (lhs.chapterIndex, lhs.startOffset, lhs.createdAt) < (rhs.chapterIndex, rhs.startOffset, rhs.createdAt)
    }
}

/// An annotation together with where its passage is in the chapter text right now.
public struct AnchoredAnnotation: Equatable, Sendable {
    public let annotation: TextAnnotation
    public let range: NSRange
}

/// One annotation's run inside a piece of displayed text (a paragraph, or a page's part of one).
public struct AnnotationMark: Equatable, Sendable {
    public let annotationId: String
    /// UTF-16 range relative to the piece.
    public let range: NSRange
    public let style: TextAnnotation.Style
    public let color: AnnotationColor

    public init(annotationId: String, range: NSRange, style: TextAnnotation.Style, color: AnnotationColor) {
        self.annotationId = annotationId
        self.range = range
        self.style = style
        self.color = color
    }

    /// The same run once the first `count` characters of the piece are left out (the reader drops
    /// a paragraph's own leading blanks before indenting it); nil when nothing of it is left.
    public func droppingLeading(_ count: Int) -> AnnotationMark? {
        guard count > 0 else { return self }
        let start = max(range.location - count, 0)
        let end = range.location + range.length - count
        guard end > start else { return nil }
        return AnnotationMark(annotationId: annotationId, range: NSRange(location: start, length: end - start), style: style, color: color)
    }
}

public enum AnnotationAnchor {
    /// Where the passage is in `chapterText` now: at its saved offset while the text there still
    /// matches, otherwise the occurrence nearest that offset; nil once the passage is gone.
    public static func range(of annotation: TextAnnotation, in chapterText: String) -> NSRange? {
        let ns = chapterText as NSString
        let length = (annotation.text as NSString).length
        guard length > 0, length <= ns.length else { return nil }
        let saved = NSRange(location: annotation.startOffset, length: length)
        if saved.location >= 0, saved.location + length <= ns.length, ns.substring(with: saved) == annotation.text {
            return saved
        }
        var best: NSRange?
        var searchStart = 0
        while searchStart < ns.length {
            let found = ns.range(of: annotation.text, options: [], range: NSRange(location: searchStart, length: ns.length - searchStart))
            guard found.location != NSNotFound else { break }
            if let current = best {
                if abs(found.location - annotation.startOffset) < abs(current.location - annotation.startOffset) { best = found }
            } else {
                best = found
            }
            if found.location > annotation.startOffset { break }  // later ones are only further away
            searchStart = found.location + 1
        }
        return best
    }

    /// Every annotation of one chapter that can still be found in its text.
    public static func anchored(_ annotations: [TextAnnotation], in chapterText: String) -> [AnchoredAnnotation] {
        annotations.compactMap { annotation in
            range(of: annotation, in: chapterText).map { AnchoredAnnotation(annotation: annotation, range: $0) }
        }
    }

    /// The runs falling inside a piece of the chapter text starting at `start`, `length` long --
    /// a highlight crossing a page break shows its own part on each page.
    public static func marks(_ anchored: [AnchoredAnnotation], inPieceAt start: Int, length: Int) -> [AnnotationMark] {
        anchored.compactMap { item in
            let lower = max(item.range.location, start)
            let upper = min(item.range.location + item.range.length, start + length)
            guard upper > lower else { return nil }
            return AnnotationMark(
                annotationId: item.annotation.id, range: NSRange(location: lower - start, length: upper - lower),
                style: item.annotation.style, color: item.annotation.color
            )
        }
    }

    /// A selection in the chapter text, minus the blank characters at its ends (what gets saved).
    public static func trimmedSelection(_ range: NSRange, in chapterText: String) -> (range: NSRange, text: String)? {
        let ns = chapterText as NSString
        guard range.location >= 0, range.length > 0, range.location + range.length <= ns.length else { return nil }
        var lower = range.location
        var upper = range.location + range.length
        let blank = CharacterSet.whitespacesAndNewlines
        func isBlank(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(ns.character(at: index)) else { return false }
            return blank.contains(scalar)
        }
        while lower < upper, isBlank(lower) { lower += 1 }
        while upper > lower, isBlank(upper - 1) { upper -= 1 }
        guard upper > lower else { return nil }
        let trimmed = NSRange(location: lower, length: upper - lower)
        return (trimmed, ns.substring(with: trimmed))
    }
}

public enum AnnotationExporter {
    /// "# 书名 · 作者", then one "## 章节" section per chapter in reading order, each passage as a
    /// quote with its note under it.
    public static func markdown(bookTitle: String, author: String, _ annotations: [TextAnnotation]) -> String {
        var lines = ["# " + (author.isEmpty ? bookTitle : "\(bookTitle) · \(author)"), "", "共 \(annotations.count) 条划线", ""]
        var currentChapter: Int?
        for annotation in annotations.sorted(by: TextAnnotation.readingOrder) {
            if annotation.chapterIndex != currentChapter {
                currentChapter = annotation.chapterIndex
                lines.append("## \(annotation.chapterTitle)")
                lines.append("")
            }
            for line in annotation.text.components(separatedBy: "\n") {
                lines.append("> " + line)
            }
            if let note = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                lines.append("")
                lines.append("笔记：" + note)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }
}

/// Saved 划线 / 笔记 (`annotations.json`).
public actor TextAnnotationStore {
    private let store: JSONFileStore<[TextAnnotation]>

    public init(fileURL: URL) {
        self.store = JSONFileStore(fileURL: fileURL)
    }

    public func all() async throws -> [TextAnnotation] {
        try await store.load() ?? []
    }

    /// One book's annotations in reading order.
    public func annotations(bookKey: String) async throws -> [TextAnnotation] {
        try await all().filter { $0.bookKey == bookKey }.sorted(by: TextAnnotation.readingOrder)
    }

    /// Adds, or replaces the one with the same id.
    public func save(_ annotation: TextAnnotation) async throws {
        var items = try await all()
        if let index = items.firstIndex(where: { $0.id == annotation.id }) {
            items[index] = annotation
        } else {
            items.append(annotation)
        }
        try await store.save(items)
    }

    public func remove(id: String) async throws {
        var items = try await all()
        items.removeAll { $0.id == id }
        try await store.save(items)
    }

    /// Restore from a backup: new ones are added, ones already here keep whichever was edited last.
    public func merge(_ incoming: [TextAnnotation]) async throws {
        var items = try await all()
        for annotation in incoming {
            if let index = items.firstIndex(where: { $0.id == annotation.id }) {
                if annotation.updatedAt > items[index].updatedAt { items[index] = annotation }
            } else {
                items.append(annotation)
            }
        }
        try await store.save(items)
    }
}
