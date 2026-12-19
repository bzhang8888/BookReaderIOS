import Foundation

public struct BookChapter: Equatable, Identifiable, Sendable {
    public var index: Int
    public var title: String
    public var url: String
    public var isVolume: Bool
    public var isVip: Bool
    public var isPay: Bool
    public var tag: String?
    /// "3256字" / "1.2万字" when the source's TOC info carries one (see `ChapterWordCount`).
    public var wordCount: String?

    public var id: String { url }

    public init(
        index: Int, title: String, url: String,
        isVolume: Bool = false, isVip: Bool = false, isPay: Bool = false, tag: String? = nil,
        wordCount: String? = nil
    ) {
        self.index = index
        self.title = title
        self.url = url
        self.isVolume = isVolume
        self.isVip = isVip
        self.isPay = isPay
        self.tag = tag
        self.wordCount = wordCount
    }

    func reindexed(_ newIndex: Int) -> BookChapter {
        BookChapter(index: newIndex, title: title, url: url, isVolume: isVolume, isVip: isVip, isPay: isPay, tag: tag, wordCount: wordCount)
    }
}
