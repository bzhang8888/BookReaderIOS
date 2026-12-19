import XCTest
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
}
