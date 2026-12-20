import Foundation

extension ShelfBook {
    /// How far through the book reading is, 0...1, by chapters (the chapter being read counts as
    /// read, like Legado's 书架进度). nil until the chapter count is known or reading has started.
    public var readingProgress: Double? {
        guard let total = totalChapterCount, total > 0, let index = lastReadChapterIndex else { return nil }
        return min(max(Double(index + 1) / Double(total), 0), 1)
    }

    /// 「12%」, 「已读完」 at the last chapter, 「<1%」 for a sliver.
    public var readingProgressText: String? {
        guard let progress = readingProgress else { return nil }
        if progress >= 1 { return "已读完" }
        let percent = Int((progress * 100).rounded(.down))
        return percent < 1 ? "<1%" : "\(percent)%"
    }
}
