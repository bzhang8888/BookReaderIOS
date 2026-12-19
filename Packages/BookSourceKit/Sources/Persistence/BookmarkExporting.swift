import Foundation

extension Bookmark {
    /// Legado's bookmark search (`BookmarkDao.flowSearch*`) covers book/chapter/text/content;
    /// `Bookmark` has no author field, so this checks book title, chapter title, excerpt and note.
    /// A blank keyword matches everything.
    public func matches(keyword: String) -> Bool {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return bookTitle.localizedCaseInsensitiveContains(trimmed)
            || chapterTitle.localizedCaseInsensitiveContains(trimmed)
            || (excerpt?.localizedCaseInsensitiveContains(trimmed) ?? false)
            || (note?.localizedCaseInsensitiveContains(trimmed) ?? false)
    }
}

public enum BookmarkExporter {
    /// "# 书签" then one "## 书名" section per book (books by title, bookmarks by chapter), each
    /// line "- 章节：摘录 —— 备注". Shared by the all-bookmarks list and the per-book TOC tab so
    /// both export the same format.
    public static func markdown(_ bookmarks: [Bookmark]) -> String {
        var lines = ["# 书签\n"]
        for (bookTitle, group) in Dictionary(grouping: bookmarks, by: \.bookTitle).sorted(by: { $0.key < $1.key }) {
            lines.append("## \(bookTitle)\n")
            for bookmark in group.sorted(by: { ($0.chapterIndex, $0.characterOffset ?? 0) < ($1.chapterIndex, $1.characterOffset ?? 0) }) {
                var line = "- \(bookmark.chapterTitle)"
                if let excerpt = bookmark.excerpt, !excerpt.isEmpty { line += "：\(excerpt)" }
                if let note = bookmark.note, !note.isEmpty { line += " —— \(note)" }
                lines.append(line)
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    public static func json(_ bookmarks: [Bookmark]) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(bookmarks) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
