import XCTest
@testable import Persistence

final class SourceScoreStoreTests: XCTestCase {
    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)")
            .appendingPathComponent("source_scores.json")
    }

    func testVotesAccumulateIntoSourceScoreWithoutDoubleCounting() async throws {
        let store = SourceScoreStore(fileURL: tempURL())
        try await store.setBookScore(origin: "s1", name: "书A", author: "甲", score: 1)
        try await store.setBookScore(origin: "s1", name: "书B", author: nil, score: 1)
        var s1 = await store.sourceScore(origin: "s1")
        XCTAssertEqual(s1, 2)

        // Flipping an up-vote to a down-vote moves the total by 2, not 1.
        try await store.setBookScore(origin: "s1", name: "书A", author: "甲", score: -1)
        s1 = await store.sourceScore(origin: "s1")
        XCTAssertEqual(s1, 0)
        let bookA = await store.bookScore(origin: "s1", name: "书A", author: "甲")
        XCTAssertEqual(bookA, -1)

        // Clearing a vote takes it back out of the total.
        try await store.setBookScore(origin: "s1", name: "书B", author: nil, score: 0)
        s1 = await store.sourceScore(origin: "s1")
        XCTAssertEqual(s1, -1)
    }

    func testScoresAreClampedAndPersistAcrossInstances() async throws {
        let url = tempURL()
        try await SourceScoreStore(fileURL: url).setBookScore(origin: "s", name: "书", author: "作", score: 5)
        let reopened = SourceScoreStore(fileURL: url)
        let snapshot = await reopened.snapshot(origins: ["s", "other"], name: "书", author: "作")
        XCTAssertEqual(snapshot.book, ["s": 1, "other": 0])
        XCTAssertEqual(snapshot.source, ["s": 1, "other": 0])
    }
}
