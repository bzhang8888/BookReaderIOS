import XCTest
import BookSourceModel
@testable import WebBookOrchestrator

final class ChangeSourceSupportTests: XCTestCase {
    func testRankingPutsVotesFirstThenSourceScoreThenChapterCount() {
        let order = ChangeSourceRanking.order([
            .init(key: "plain-short", chapterCount: 100),
            .init(key: "downvoted", bookScore: -1, chapterCount: 999),
            .init(key: "plain-long", chapterCount: 500),
            .init(key: "liked-source", sourceScore: 3),
            .init(key: "upvoted", bookScore: 1, chapterCount: 10),
            .init(key: "plain-unknown")
        ])
        XCTAssertEqual(order, ["upvoted", "liked-source", "plain-long", "plain-short", "plain-unknown", "downvoted"])
    }

    func testTiesKeepOriginalOrder() {
        XCTAssertEqual(ChangeSourceRanking.order([.init(key: "a"), .init(key: "b"), .init(key: "c")]), ["a", "b", "c"])
    }

    func testCacheExpires() {
        var clock = Date(timeIntervalSince1970: 1_000)
        let cache = ExpiringCache<[Int]>(lifetime: 60, now: { clock })
        cache.store([1, 2], for: "k")
        clock += 30
        XCTAssertEqual(cache.value(for: "k")?.value, [1, 2])
        XCTAssertEqual(cache.value(for: "k")?.storedAt, Date(timeIntervalSince1970: 1_000))
        clock += 31
        XCTAssertNil(cache.value(for: "k"))
        cache.store([3], for: "k")
        cache.remove("k")
        XCTAssertNil(cache.value(for: "k"))
    }

    private func hit(_ source: String, author: String = "某人") -> SearchResult {
        SearchResult(
            bookSourceUrl: "https://\(source).com", bookSourceName: source, name: "某书", author: author,
            intro: nil, lastChapter: nil, bookUrl: "https://\(source).com/b", coverUrl: nil, wordCount: nil
        )
    }

    func testSearchStateIsPerBookAndRemembersWhichSourcesAnswered() {
        let sources = ["a", "b", "c"].map { BookSource(bookSourceUrl: "https://\($0).com", bookSourceName: $0) }
        var state = ChangeSourceSearchState()
        state.record([hit("a")], from: "https://a.com")
        state.record([], from: "https://b.com")
        XCTAssertEqual(state.remaining(sources).map(\.bookSourceName), ["c"], "an interrupted search carries on")
        XCTAssertEqual(state.groups.count, 1)

        // Same book whichever source it's on now, and however the site wrote the author.
        XCTAssertEqual(
            ChangeSourceSearchState.key(name: "某书", author: "作者：某人", sourceType: 0),
            ChangeSourceSearchState.key(name: "某书 ", author: "某人", sourceType: 0)
        )
        XCTAssertNotEqual(
            ChangeSourceSearchState.key(name: "某书", author: "某人", sourceType: 0),
            ChangeSourceSearchState.key(name: "某书", author: "某人", sourceType: 1)
        )
    }

    func testTheSourceBeingReadIsLeftOutOfTheList() {
        let groups = SearchResultGrouper.merge([hit("a"), hit("b"), hit("a", author: "别人")], into: [])
        let shown = ChangeSourceSearchState.hiding(sourceUrl: "https://a.com", in: groups)
        XCTAssertEqual(shown.count, 1, "the book only source a had disappears")
        XCTAssertEqual(shown[0].entries.map(\.bookSourceName), ["b"])
    }
}
