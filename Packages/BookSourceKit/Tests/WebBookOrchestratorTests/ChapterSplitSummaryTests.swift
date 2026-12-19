import XCTest
@testable import WebBookOrchestrator

final class ChapterSplitSummaryTests: XCTestCase {
    private func chapter(_ title: String, length: Int) -> TxtChapterSplitter.Chapter {
        TxtChapterSplitter.Chapter(title: title, text: String(repeating: "字", count: length))
    }

    func testCountsAndLongestChapter() {
        let summary = ChapterSplitSummary(chapters: [chapter("一", length: 100), chapter("二", length: 300), chapter("三", length: 200)])
        XCTAssertEqual(summary.chapterCount, 3)
        XCTAssertEqual(summary.totalCharacters, 600)
        XCTAssertEqual(summary.longestChapterTitle, "二")
        XCTAssertEqual(summary.longestChapterCharacters, 300)
        XCTAssertNil(summary.warning)
    }

    func testWarnsWhenAWholeNovelIsOneChapter() {
        let summary = ChapterSplitSummary(chapters: [chapter("书", length: 200_000)])
        XCTAssertNotNil(summary.warning)
    }

    func testShortSingleChapterIsFine() {
        XCTAssertNil(ChapterSplitSummary(chapters: [chapter("短篇", length: 5_000)]).warning)
    }

    func testWarnsWhenOneChapterDwarfsTheRest() {
        var chapters = (1...20).map { chapter("第\($0)章", length: 3_000) }
        chapters.append(chapter("第21章", length: 80_000))
        let summary = ChapterSplitSummary(chapters: chapters)
        XCTAssertEqual(summary.longestChapterTitle, "第21章")
        XCTAssertTrue(summary.warning?.contains("第21章") == true)
    }

    func testUniformlyLongChaptersDoNotWarn() {
        let chapters = (1...5).map { chapter("卷\($0)", length: 60_000) }
        XCTAssertNil(ChapterSplitSummary(chapters: chapters).warning)
    }

    func testEmpty() {
        let summary = ChapterSplitSummary(chapters: [])
        XCTAssertEqual(summary.chapterCount, 0)
        XCTAssertNil(summary.longestChapterTitle)
        XCTAssertNil(summary.warning)
    }
}
