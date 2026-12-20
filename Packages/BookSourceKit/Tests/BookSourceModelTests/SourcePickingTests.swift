import XCTest
@testable import BookSourceModel

final class SourcePickingTests: XCTestCase {
    private let sources = [
        BookSource(bookSourceUrl: "https://qidian.com", bookSourceName: "起点", bookSourceGroup: "正版,精品"),
        BookSource(bookSourceUrl: "https://biquge.net", bookSourceName: "笔趣阁", bookSourceGroup: "笔趣"),
        BookSource(bookSourceUrl: "https://fanqie.com", bookSourceName: "番茄", bookSourceGroup: "正版"),
    ]

    func testFilterByKeywordAndGroup() {
        XCTAssertEqual(SourcePicking.filter(sources, keyword: "", group: nil).count, 3)
        XCTAssertEqual(SourcePicking.filter(sources, keyword: "笔趣", group: nil).map(\.bookSourceName), ["笔趣阁"])
        XCTAssertEqual(SourcePicking.filter(sources, keyword: "QIDIAN", group: nil).map(\.bookSourceName), ["起点"])
        XCTAssertEqual(SourcePicking.filter(sources, keyword: "", group: "正版").map(\.bookSourceName), ["起点", "番茄"])
        XCTAssertEqual(SourcePicking.filter(sources, keyword: "番", group: "正版").map(\.bookSourceName), ["番茄"])
        XCTAssertTrue(SourcePicking.filter(sources, keyword: "番", group: "笔趣").isEmpty)
    }

    func testRecentsKeepOrderAndDropMissingSources() {
        let recents = ["https://fanqie.com", "https://gone.com", "https://qidian.com"]
        XCTAssertEqual(SourcePicking.recents(recents, in: sources).map(\.bookSourceName), ["番茄", "起点"])
    }

    func testRememberingMovesToFrontAndCaps() {
        XCTAssertEqual(SourcePicking.remembering("b", in: ["a", "b", "c"]), ["b", "a", "c"])
        XCTAssertEqual(SourcePicking.remembering("z", in: ["a", "b", "c"], limit: 3), ["z", "a", "b"])
        XCTAssertEqual(SourcePicking.decode(SourcePicking.encode(["x", "y"])), ["x", "y"])
        XCTAssertEqual(SourcePicking.decode(""), [])
    }
}
