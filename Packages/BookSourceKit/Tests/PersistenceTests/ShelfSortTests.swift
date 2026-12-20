import XCTest
@testable import Persistence

final class ShelfSortTests: XCTestCase {
    private func book(
        _ name: String, author: String? = nil, added: Double = 0, read: Double? = nil, updated: Double? = nil,
        order: Int? = nil, pinned: Double? = nil
    ) -> ShelfBook {
        ShelfBook(
            bookSourceUrl: "s", bookUrl: "u:\(name)", name: name, author: author, tocUrl: "t",
            addedAt: Date(timeIntervalSince1970: added), lastReadAt: read.map(Date.init(timeIntervalSince1970:)),
            pinnedAt: pinned.map(Date.init(timeIntervalSince1970:)),
            latestChapterAt: updated.map(Date.init(timeIntervalSince1970:)), order: order
        )
    }

    private func names(_ sort: ShelfSort, _ books: [ShelfBook]) -> [String] {
        sort.sorted(books).map(\.name)
    }

    func testTimeBasedSorts() {
        let books = [
            book("甲", added: 10, read: 100, updated: 20),
            book("乙", added: 30, read: 50, updated: 300),
            book("丙", added: 40),
        ]
        XCTAssertEqual(names(.recentlyRead, books), ["甲", "乙", "丙"])
        XCTAssertEqual(names(.recentlyUpdated, books), ["乙", "丙", "甲"])
        XCTAssertEqual(names(.smart, books), ["乙", "甲", "丙"])
        XCTAssertEqual(names(.recentlyAdded, books), ["丙", "乙", "甲"])
    }

    func testAuthorSortPutsBooksWithoutAnAuthorLast() {
        let books = [book("b2", author: "Bob"), book("x"), book("a1", author: "Alice"), book("b1", author: "Bob")]
        XCTAssertEqual(names(.author, books), ["a1", "b1", "b2", "x"])
    }

    func testManualOrderThenUnplacedByNewest() {
        let books = [book("新", added: 50), book("二", order: 1), book("旧", added: 5), book("一", order: 0)]
        XCTAssertEqual(names(.manual, books), ["一", "二", "新", "旧"])
    }

    func testPinnedAlwaysFirst() {
        let books = [book("甲", order: 0), book("乙", order: 1, pinned: 9)]
        XCTAssertEqual(names(.manual, books), ["乙", "甲"])
        XCTAssertEqual(names(.name, books).first, "乙")
    }

    func testStoredValueFallback() {
        XCTAssertEqual(ShelfSort(stored: "manual"), .manual)
        XCTAssertEqual(ShelfSort(stored: "nonsense"), .recentlyRead)
    }

    func testReorderInAFilteredViewKeepsTheOtherBooksInPlace() {
        // Shelf: A B C D E; the tab shows B, D, E. Drag E to the top of the tab.
        let all = ["A", "B", "C", "D", "E"]
        let result = ShelfSort.reorder(all: all, visible: ["B", "D", "E"], from: IndexSet(integer: 2), to: 0)
        XCTAssertEqual(result, ["A", "E", "C", "B", "D"])
        // Whole shelf visible: move A after C.
        XCTAssertEqual(ShelfSort.reorder(all: all, visible: all, from: IndexSet(integer: 0), to: 3), ["B", "C", "A", "D", "E"])
        // Moving several at once.
        XCTAssertEqual(ShelfSort.reorder(all: all, visible: all, from: IndexSet([3, 4]), to: 0), ["D", "E", "A", "B", "C"])
    }

    func testManualOrderIsStored() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)").appendingPathComponent("shelf.json")
        let store = ShelfStore(fileURL: url)
        for name in ["甲", "乙", "丙"] { try await store.addOrUpdate(book(name)) }
        try await store.setManualOrder(["u:丙", "u:甲", "u:乙"])
        let stored = try await store.all()
        XCTAssertEqual(ShelfSort.manual.sorted(stored).map(\.name), ["丙", "甲", "乙"])
    }

    func testRebuildingAnEntryKeepsItsManualPositionAndUpdateTime() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)").appendingPathComponent("shelf.json")
        let store = ShelfStore(fileURL: url)
        try await store.addOrUpdate(book("甲", updated: 77))
        try await store.setManualOrder(["u:甲"])
        try await store.addOrUpdate(book("甲"))  // e.g. the detail page re-adding it without these fields
        let stored = try await store.all().first
        XCTAssertEqual(stored?.order, 0)
        XCTAssertEqual(stored?.latestChapterAt, Date(timeIntervalSince1970: 77))
    }
}
