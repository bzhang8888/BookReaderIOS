import XCTest
@testable import Persistence

final class BookmarkExportingTests: XCTestCase {
    private func mark(_ book: String, _ index: Int, _ chapter: String, offset: Int? = nil, excerpt: String? = nil, note: String? = nil) -> Bookmark {
        Bookmark(
            isLocal: true, bookIdentifier: book, bookTitle: book, chapterIndex: index, chapterTitle: chapter,
            characterOffset: offset, excerpt: excerpt, note: note
        )
    }

    func testMatchesSearchesTitlesExcerptAndNote() {
        let bookmark = mark("三体", 3, "第三章 宇宙闪烁", excerpt: "倒计时出现了", note: "关键情节")
        XCTAssertTrue(bookmark.matches(keyword: "三体"))
        XCTAssertTrue(bookmark.matches(keyword: "闪烁"))
        XCTAssertTrue(bookmark.matches(keyword: "倒计时"))
        XCTAssertTrue(bookmark.matches(keyword: "关键"))
        XCTAssertTrue(bookmark.matches(keyword: "   "))
        XCTAssertFalse(bookmark.matches(keyword: "罗辑"))
    }

    func testMarkdownGroupsByBookAndOrdersByPosition() {
        let markdown = BookmarkExporter.markdown([
            mark("乙书", 5, "第五章", excerpt: "后"),
            mark("甲书", 2, "第二章", offset: 900, excerpt: "后面"),
            mark("甲书", 2, "第二章", offset: 10, excerpt: "前面", note: "备注"),
            mark("甲书", 1, "第一章")
        ])
        XCTAssertEqual(markdown, """
        # 书签

        ## 乙书

        - 第五章：后

        ## 甲书

        - 第一章
        - 第二章：前面 —— 备注
        - 第二章：后面

        """)
    }

    func testJsonRoundTrips() throws {
        let original = [mark("书", 1, "章", offset: 5, excerpt: "摘", note: "注")]
        let json = try XCTUnwrap(BookmarkExporter.json(original))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode([Bookmark].self, from: Data(json.utf8))
        XCTAssertEqual(decoded.map(\.chapterTitle), ["章"])
        XCTAssertEqual(decoded.first?.characterOffset, 5)
    }
}
