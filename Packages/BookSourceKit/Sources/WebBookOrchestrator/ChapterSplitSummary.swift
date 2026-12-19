import Foundation

/// The numbers the local-import preview screen shows before committing an import, plus a
/// heuristic "this split looks wrong" warning -- the point of previewing is catching a TXT whose
/// heading convention none of the split rules matched (one giant chapter) or matched only
/// sporadically (a few chapters swallowing most of the book), *before* it lands on the shelf.
public struct ChapterSplitSummary: Equatable {
    public let chapterCount: Int
    public let totalCharacters: Int
    public let longestChapterTitle: String?
    public let longestChapterCharacters: Int
    public let warning: String?

    /// A single chapter this long is almost certainly an unsplit novel, not a genuine short story.
    static let unsplitThreshold = 30_000
    /// Real web-novel chapters rarely run past this; one that does usually means headings were
    /// missed and several chapters merged.
    static let oversizedChapterThreshold = 50_000

    public init(chapters: [TxtChapterSplitter.Chapter]) {
        chapterCount = chapters.count
        let lengths = chapters.map { $0.text.count }
        totalCharacters = lengths.reduce(0, +)
        if let maxIndex = lengths.indices.max(by: { lengths[$0] < lengths[$1] }) {
            longestChapterTitle = chapters[maxIndex].title
            longestChapterCharacters = lengths[maxIndex]
        } else {
            longestChapterTitle = nil
            longestChapterCharacters = 0
        }

        if chapters.count == 1, totalCharacters > Self.unsplitThreshold {
            warning = "整本书只分出了 1 章，可能没有识别到章节标题，可以换一个分章规则试试"
        } else if chapters.count > 1, longestChapterCharacters > Self.oversizedChapterThreshold {
            let sorted = lengths.sorted()
            let median = sorted[sorted.count / 2]
            warning = longestChapterCharacters > max(median, 1) * 5
                ? "「\(longestChapterTitle ?? "")」有 \(longestChapterCharacters) 字，远长于其他章节，可能有章节标题没识别到"
                : nil
        } else {
            warning = nil
        }
    }
}
