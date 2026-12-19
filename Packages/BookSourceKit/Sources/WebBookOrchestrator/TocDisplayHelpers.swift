import Foundation

/// Chapter word counts for the TOC -- Legado's "加载字数" (`AppConfig.tocCountWords`).
public enum ChapterWordCount {
    /// Legado's `AppPattern.wordCountRegex`: a count like "3256字" / "1.2万字", either at the start
    /// of the TOC rule's info string, after "字数：", or after whitespace.
    private static let regex = try! NSRegularExpression(pattern: #"(?:^|字数[：:、]?|\s+)([0-9万千百\.]{1,6}字)"#)

    /// Pulls a word count out of the string a source's TOC `updateTime` rule returns (Legado packs
    /// both into that one field, e.g. "2024-01-01 3256字"). Returns the count and the info with the
    /// count removed, mirroring `BookChapterList`'s `tag = info.replaceFirst(match.value, "")`.
    public static func extract(fromInfo info: String?) -> (wordCount: String?, remainingInfo: String?) {
        guard let info, !info.isEmpty else { return (nil, info) }
        let ns = info as NSString
        guard let match = regex.firstMatch(in: info, range: NSRange(location: 0, length: ns.length)) else {
            return (nil, info)
        }
        let count = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespaces)
        let rest = ns.replacingCharacters(in: match.range, with: "").trimmingCharacters(in: .whitespaces)
        return (count, rest.isEmpty ? nil : rest)
    }

    /// Legado's `StringUtils.wordCountFormat(Int)`: "850字", "1.2万字" (one decimal, dropped when
    /// zero), "" for zero.
    public static func format(characterCount: Int) -> String {
        guard characterCount > 0 else { return "" }
        guard characterCount > 10_000 else { return "\(characterCount)字" }
        let tenThousands = (Double(characterCount) / 10_000 * 10).rounded() / 10
        let text = tenThousands == tenThousands.rounded()
            ? String(Int(tenThousands))
            : String(format: "%.1f", tenThousands)
        return "\(text)万字"
    }
}

/// Volume ("卷") structure of a chapter list, for collapsible volume headers in the TOC: each
/// volume header owns every chapter after it up to the next header. Chapters before the first
/// header belong to no volume and can't be collapsed.
public enum TocVolumeGrouping {
    /// For every position: the position of the volume header it falls under (a header maps to
    /// itself), or nil before the first header.
    public static func owningVolumes(isVolume: [Bool]) -> [Int?] {
        var current: Int?
        return isVolume.enumerated().map { position, volume in
            if volume { current = position }
            return current
        }
    }

    /// Positions still shown when the headers in `collapsed` are folded: headers always stay
    /// visible, their chapters disappear.
    public static func visiblePositions(isVolume: [Bool], collapsed: Set<Int>) -> [Int] {
        let owners = owningVolumes(isVolume: isVolume)
        return isVolume.indices.filter { position in
            isVolume[position] || owners[position].map { !collapsed.contains($0) } ?? true
        }
    }

    public static func hasVolumes(_ isVolume: [Bool]) -> Bool { isVolume.contains(true) }
}

/// Legado's "拆分超长章节" (`Book.splitLongChapter`) for local TXT books: a chapter whose text runs
/// past `maxLength` -- usually several real chapters merged because their headings weren't
/// recognized -- is cut into pieces titled "原标题(1)", "原标题(2)"… Legado measures in bytes
/// (100 KiB per chapter, 10 KiB pieces); these are character counts tuned to land in the same
/// ballpark for Chinese text while keeping pieces a comfortable reading length.
public enum LongChapterSplitter {
    public static let defaultMaxLength = 30_000
    public static let defaultPieceLength = 10_000

    public static func split(
        _ chapters: [TxtChapterSplitter.Chapter],
        maxLength: Int = defaultMaxLength, pieceLength: Int = defaultPieceLength
    ) -> [TxtChapterSplitter.Chapter] {
        chapters.flatMap { chapter -> [TxtChapterSplitter.Chapter] in
            guard chapter.text.count > maxLength else { return [chapter] }
            let pieces = cut(chapter.text, pieceLength: pieceLength)
            guard pieces.count > 1 else { return [chapter] }
            return pieces.enumerated().map { TxtChapterSplitter.Chapter(title: "\(chapter.title)(\($0.offset + 1))", text: $0.element) }
        }
    }

    /// Cuts at the first line break at or after every `pieceLength` characters, so a paragraph is
    /// never split mid-sentence; a final fragment shorter than a fifth of a piece is folded into the
    /// previous piece rather than becoming a near-empty chapter.
    static func cut(_ text: String, pieceLength: Int) -> [String] {
        var pieces: [String] = []
        var current = ""
        var currentCount = 0
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if !current.isEmpty || currentCount > 0 { current += "\n" }
            current += line
            currentCount += line.count + 1
            if currentCount >= pieceLength {
                pieces.append(current)
                current = ""
                currentCount = 0
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let last = pieces.last, current.count < pieceLength / 5 {
                pieces[pieces.count - 1] = last + "\n" + current
            } else {
                pieces.append(current)
            }
        }
        return pieces
    }
}
