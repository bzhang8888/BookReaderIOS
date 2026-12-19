import XCTest
@testable import WebBookOrchestrator

final class BookShareTextTests: XCTestCase {
    func testIncludesNameAuthorAndUrl() {
        let text = BookShareText.make(name: "我的小说", author: "某作者", bookUrl: "https://example.com/book/1")
        XCTAssertEqual(text, "《我的小说》 某作者\nhttps://example.com/book/1")
    }

    func testOmitsMissingOrBlankAuthor() {
        XCTAssertEqual(
            BookShareText.make(name: "我的小说", author: nil, bookUrl: "https://example.com/b"),
            "《我的小说》\nhttps://example.com/b"
        )
        XCTAssertEqual(
            BookShareText.make(name: "我的小说", author: "  ", bookUrl: "https://example.com/b"),
            "《我的小说》\nhttps://example.com/b"
        )
    }

    func testTrimsWhitespaceAroundNameAndAuthor() {
        XCTAssertEqual(
            BookShareText.make(name: " 我的小说\n", author: " 某作者 ", bookUrl: "u"),
            "《我的小说》 某作者\nu"
        )
    }

    func testFallsBackToJustTheUrlWhenNameAndAuthorAreBlank() {
        XCTAssertEqual(BookShareText.make(name: "", author: nil, bookUrl: "https://example.com/b"), "https://example.com/b")
    }
}
