import XCTest
@testable import Persistence

final class ShelfBookProgressTests: XCTestCase {
    private func book(read index: Int?, of total: Int?) -> ShelfBook {
        ShelfBook(
            bookSourceUrl: "s", bookUrl: "b", name: "书", tocUrl: "t",
            lastReadChapterIndex: index, totalChapterCount: total
        )
    }

    func testProgressByChapters() {
        XCTAssertNil(book(read: 3, of: nil).readingProgress, "chapter count unknown")
        XCTAssertNil(book(read: nil, of: 100).readingProgress, "not started")
        XCTAssertNil(book(read: 3, of: 0).readingProgress)
        XCTAssertEqual(book(read: 0, of: 200).readingProgressText, "<1%")
        XCTAssertEqual(book(read: 11, of: 100).readingProgress, 0.12)
        XCTAssertEqual(book(read: 11, of: 100).readingProgressText, "12%")
        XCTAssertEqual(book(read: 99, of: 100).readingProgressText, "已读完")
        XCTAssertEqual(book(read: 150, of: 100).readingProgress, 1, "a stale total never shows more than 100%")
    }
}
