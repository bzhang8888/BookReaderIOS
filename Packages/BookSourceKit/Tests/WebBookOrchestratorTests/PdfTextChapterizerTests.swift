import XCTest
@testable import WebBookOrchestrator

final class PdfTextChapterizerTests: XCTestCase {
    func testRejoinsVisualLineBreaksButKeepsParagraphsAndHeadings() {
        let page = """
        第一章 开始
        　　他走进了那座古老的城，城里的人都在
        说着同样的话。
        　　第二段从这里开始，
        然后在下一行结束！
        12
        """
        let chapters = PdfTextChapterizer.chapters(pageTexts: [page], rules: [], fallbackTitle: "书")
        XCTAssertEqual(chapters.map(\.title), ["第一章 开始"])
        XCTAssertEqual(
            chapters[0].text.trimmingCharacters(in: .whitespacesAndNewlines),
            "他走进了那座古老的城，城里的人都在说着同样的话。\n第二段从这里开始，然后在下一行结束！"
        )
    }

    func testSplitsAcrossPagesByChapterHeadings() {
        let pages = ["第一章 甲\n甲的内容。", "- 2 -\n第二章 乙\n乙的内容。", "第 3 页\n乙的后续。"]
        let chapters = PdfTextChapterizer.chapters(pageTexts: pages, rules: [], fallbackTitle: "书")
        XCTAssertEqual(chapters.map(\.title), ["第一章 甲", "第二章 乙"])
        XCTAssertTrue(chapters[1].text.contains("乙的内容。\n乙的后续。"))
        XCTAssertFalse(chapters[1].text.contains("2 -"))
    }

    func testWithoutHeadingsLongPdfIsChunkedByPageRange() {
        let pages = (1...23).map { "这是第\($0)页的正文。" }
        let chapters = PdfTextChapterizer.chapters(pageTexts: pages, rules: [], fallbackTitle: "书", pagesPerChunk: 10)
        XCTAssertEqual(chapters.map(\.title), ["第 1–10 页", "第 11–20 页", "第 21–23 页"])
        XCTAssertTrue(chapters[2].text.hasPrefix("这是第21页的正文。"))
    }

    func testWithoutHeadingsShortPdfIsOneChapter() {
        let chapters = PdfTextChapterizer.chapters(pageTexts: ["短文。", "第二页。"], rules: [], fallbackTitle: "短篇")
        XCTAssertEqual(chapters.map(\.title), ["短篇"])
    }

    func testScannedPdfWithNoTextYieldsNoChapters() {
        XCTAssertTrue(PdfTextChapterizer.chapters(pageTexts: ["", "  \n ", "3"], rules: [], fallbackTitle: "书").isEmpty)
    }

    func testLatinLinesRejoinWithASpaceAndHyphenatedBreaksMerge() {
        let text = PdfTextChapterizer.reflow("The quick brown\nfox jumps over the extra-\nordinary dog.", headingPatterns: [])
        XCTAssertEqual(text, "The quick brown fox jumps over the extraordinary dog.")
    }

    func testCustomSplitRuleIsUsed() {
        let pages = ["Chapter 1\nOne.", "Chapter 2\nTwo."]
        let chapters = PdfTextChapterizer.chapters(pageTexts: pages, rules: [#"^Chapter \d+$"#], fallbackTitle: "Book")
        XCTAssertEqual(chapters.map(\.title), ["Chapter 1", "Chapter 2"])
    }
}
