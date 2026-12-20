import XCTest
import BookSourceModel
import NetworkClient
import WebBookOrchestrator
@testable import Persistence

/// Serves a TOC page per book; counts concurrent requests; one host can be made to fail.
private actor TocClient: HTTPClient {
    let chaptersByTocURL: [String: Int]
    let delayNanoseconds: UInt64
    private(set) var inFlight = 0
    private(set) var peak = 0

    init(chaptersByTocURL: [String: Int], delayNanoseconds: UInt64 = 0) {
        self.chaptersByTocURL = chaptersByTocURL
        self.delayNanoseconds = delayNanoseconds
    }

    func fetch(_ request: HTTPRequest) async throws -> HTTPResponse {
        inFlight += 1
        peak = max(peak, inFlight)
        defer { inFlight -= 1 }
        if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
        guard let count = chaptersByTocURL[request.url] else { throw HTTPClientError.invalidURL(request.url) }
        let items = (1...max(count, 1)).prefix(count).map { #"<li><a href="/c/\#($0)">第\#($0)章</a></li>"# }.joined()
        return HTTPResponse(finalURL: request.url, statusCode: 200, body: "<ul class=\"toc\">\(items)</ul>")
    }
}

final class ShelfUpdateCheckerTests: XCTestCase {
    private let source: BookSource = {
        var toc = TocRule()
        toc.chapterList = "@css:.toc li"
        toc.chapterName = "@css:a@text"
        toc.chapterUrl = "@css:a@href"
        return BookSource(bookSourceUrl: "https://s.example.com", bookSourceName: "源", ruleToc: toc)
    }()

    private func book(_ n: Int, known: Int?, canUpdate: Bool? = nil, source: String = "https://s.example.com") -> ShelfBook {
        ShelfBook(
            bookSourceUrl: source, bookUrl: "https://s.example.com/b/\(n)", name: "书\(n)",
            tocUrl: "https://s.example.com/b/\(n)/toc", totalChapterCount: known, canUpdate: canUpdate
        )
    }

    func testSkipsStoppedBooksAndBooksWithoutASource() {
        let books = [book(1, known: 3), book(2, known: 3, canUpdate: false), book(3, known: 3, source: "https://gone.com")]
        XCTAssertEqual(ShelfUpdateChecker.checkable(books, sources: [source]).map(\.book.bookUrl), ["https://s.example.com/b/1"])
    }

    func testReportsCountsNewChaptersAndFailures() async {
        let client = TocClient(chaptersByTocURL: [
            "https://s.example.com/b/1/toc": 5,
            "https://s.example.com/b/2/toc": 2,
        ])
        let books = [book(1, known: 3), book(2, known: nil), book(4, known: 7)]
        var outcomes: [String: ShelfUpdateChecker.Outcome] = [:]
        for await outcome in ShelfUpdateChecker.check(books, sources: [source], httpClient: client) {
            outcomes[outcome.bookUrl] = outcome
        }
        XCTAssertEqual(outcomes["https://s.example.com/b/1"]?.chapterCount, 5)
        XCTAssertEqual(outcomes["https://s.example.com/b/1"]?.newChapters, 2)
        XCTAssertEqual(outcomes["https://s.example.com/b/1"]?.lastChapterTitle, "第5章")
        XCTAssertEqual(outcomes["https://s.example.com/b/2"]?.newChapters, 0, "first time the count is learned isn't an update")
        XCTAssertNil(outcomes["https://s.example.com/b/4"]?.chapterCount, "failed fetch")
        XCTAssertEqual(outcomes["https://s.example.com/b/4"]?.newChapters, 0)
    }

    func testAtMostTheGivenNumberOfBooksAreFetchedAtOnce() async {
        var tocs: [String: Int] = [:]
        let books = (1...10).map { n -> ShelfBook in
            tocs["https://s.example.com/b/\(n)/toc"] = 1
            return book(n, known: 1)
        }
        let client = TocClient(chaptersByTocURL: tocs, delayNanoseconds: 20_000_000)
        var count = 0
        for await _ in ShelfUpdateChecker.check(books, sources: [source], httpClient: client, concurrency: 3) { count += 1 }
        XCTAssertEqual(count, 10)
        let peak = await client.peak
        XCTAssertLessThanOrEqual(peak, 3)
    }

    func testNewChapterTimestampOnlyWhenTheCountGrows() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)").appendingPathComponent("shelf.json")
        let store = ShelfStore(fileURL: url)
        try await store.addOrUpdate(book(1, known: nil))
        let t1 = Date(timeIntervalSince1970: 1_000)
        try await store.updateTotalChapterCount(bookUrl: "https://s.example.com/b/1", count: 10, now: t1)
        var stored = try await store.all().first
        XCTAssertNil(stored?.latestChapterAt, "learning the count for the first time isn't an update")
        try await store.updateTotalChapterCount(bookUrl: "https://s.example.com/b/1", count: 10, now: t1)
        stored = try await store.all().first
        XCTAssertNil(stored?.latestChapterAt)
        let t2 = Date(timeIntervalSince1970: 2_000)
        try await store.updateTotalChapterCount(bookUrl: "https://s.example.com/b/1", count: 12, now: t2)
        stored = try await store.all().first
        XCTAssertEqual(stored?.latestChapterAt, t2)
        // Round-trips through the file.
        let reread = try await ShelfStore(fileURL: url).all().first
        XCTAssertEqual(reread?.latestChapterAt, t2)
    }

    func testAutoCheckPolicy() {
        let now = Date(timeIntervalSince1970: 10_000)
        XCTAssertTrue(ShelfAutoUpdatePolicy.shouldCheck(lastCheck: nil, now: now))
        XCTAssertFalse(ShelfAutoUpdatePolicy.shouldCheck(lastCheck: now.addingTimeInterval(-60), now: now))
        XCTAssertTrue(ShelfAutoUpdatePolicy.shouldCheck(lastCheck: now.addingTimeInterval(-600), now: now))
        XCTAssertEqual(ShelfAutoUpdatePolicy.summary(checked: 5, updatedBooks: 2, newChapters: 7, failed: 0), "2 本书有更新，共 7 章新内容")
        XCTAssertEqual(ShelfAutoUpdatePolicy.summary(checked: 5, updatedBooks: 0, newChapters: 0, failed: 1), "检查了 5 本书，没有新章节（1 本没连上书源）")
    }
}
