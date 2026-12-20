import XCTest
@testable import Persistence

final class LocalShelfSyncTests: XCTestCase {
    private func local(_ id: String, title: String = "书", chapters: Int = 3, read: (Int, Double)? = nil) -> LocalBook {
        LocalBook(
            id: id, title: title, addedAt: Date(timeIntervalSince1970: 10),
            chapters: (1...chapters).map { LocalChapter(title: "第\($0)章", text: "正文") },
            lastReadChapterIndex: read?.0, lastReadAt: read.map { Date(timeIntervalSince1970: $0.1) }
        )
    }

    func testLocalEntryAddressingAndDefaults() {
        let entry = ShelfBook.forLocalBook(local("abc", title: "本地小说", chapters: 5, read: (2, 100)))
        XCTAssertTrue(entry.isLocal)
        XCTAssertEqual(entry.localBookId, "abc")
        XCTAssertEqual(entry.bookUrl, "local://abc")
        XCTAssertEqual(entry.groups, ["本地"])
        XCTAssertEqual(entry.totalChapterCount, 5)
        XCTAssertEqual(entry.lastReadChapterIndex, 2)
        XCTAssertEqual(entry.lastReadChapterTitle, "第3章")
        XCTAssertEqual(entry.lastChapterTitle, "第5章")
        let online = ShelfBook(bookSourceUrl: "https://s.com", bookUrl: "https://s.com/b/1", name: "网文", tocUrl: "t")
        XCTAssertFalse(online.isLocal)
        XCTAssertNil(online.localBookId)
    }

    func testPlanAddsRemovesAndUpdates() {
        var renamedEntry = ShelfBook.forLocalBook(local("keep", title: "旧名", chapters: 3))
        renamedEntry.groups = ["我的分组"]
        let goneEntry = ShelfBook.forLocalBook(local("gone"))
        let online = ShelfBook(bookSourceUrl: "https://s.com", bookUrl: "https://s.com/b/1", name: "网文", tocUrl: "t")
        let plan = LocalShelfSync.plan(
            shelf: [renamedEntry, goneEntry, online],
            local: [local("keep", title: "新名", chapters: 4, read: (1, 500)), local("new")]
        )
        XCTAssertEqual(plan.add.map(\.bookUrl), ["local://new"])
        XCTAssertEqual(plan.remove, ["local://gone"])
        XCTAssertEqual(plan.update.count, 1)
        let updated = plan.update[0]
        XCTAssertEqual(updated.name, "新名")
        XCTAssertEqual(updated.totalChapterCount, 4)
        XCTAssertEqual(updated.groups, ["我的分组"], "the user's grouping stays")
        XCTAssertEqual(updated.lastReadChapterIndex, 1)
    }

    func testNothingToDoWhenInSync() {
        let book = local("a", read: (0, 100))
        XCTAssertTrue(LocalShelfSync.plan(shelf: [ShelfBook.forLocalBook(book)], local: [book]).isEmpty)
    }

    func testOlderLocalProgressDoesNotOverwriteNewerShelfProgress() {
        let book = local("a", read: (0, 100))
        var entry = ShelfBook.forLocalBook(book)
        entry.lastReadChapterIndex = 2
        entry.lastReadAt = Date(timeIntervalSince1970: 900)
        XCTAssertTrue(LocalShelfSync.plan(shelf: [entry], local: [book]).isEmpty)
    }

    func testStoreSync() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)").appendingPathComponent("shelf.json")
        let store = ShelfStore(fileURL: url)
        let changed = try await store.syncLocalBooks([local("x"), local("y")])
        XCTAssertTrue(changed)
        var all = try await store.all()
        XCTAssertEqual(Set(all.map(\.bookUrl)), ["local://x", "local://y"])
        let again = try await store.syncLocalBooks([local("x"), local("y")])
        XCTAssertFalse(again)
        try await store.syncLocalBooks([local("y")])
        all = try await store.all()
        XCTAssertEqual(all.map(\.bookUrl), ["local://y"])
    }
}
