import XCTest
import BookSourceModel
@testable import Persistence

final class BookSourceBatchTests: XCTestCase {
    func testGroupStringEditing() {
        XCTAssertEqual(BookSourceGroups.names(" 精品，快速;精品 "), ["精品", "快速"])
        XCTAssertEqual(BookSourceGroups.adding("新组", to: "精品,快速"), "精品,快速,新组")
        XCTAssertEqual(BookSourceGroups.adding("精品", to: "精品,快速"), "精品,快速")
        XCTAssertEqual(BookSourceGroups.adding("甲", to: nil), "甲")
        XCTAssertEqual(BookSourceGroups.removing("精品", from: "精品,快速"), "快速")
        XCTAssertNil(BookSourceGroups.removing("精品", from: "精品"))
        XCTAssertEqual(BookSourceGroups.removing("没有", from: "精品"), "精品")
    }

    private func sources() -> [BookSource] {
        ["a", "b", "c", "d"].map { BookSource(bookSourceUrl: "https://\($0).com", bookSourceName: $0) }
    }

    func testMovingToTopAndBottomKeepsRelativeOrder() {
        let picked: Set<String> = ["https://c.com", "https://a.com"]
        XCTAssertEqual(BookSourceGroups.moving(picked, toTop: true, in: sources()).map(\.bookSourceName), ["a", "c", "b", "d"])
        XCTAssertEqual(BookSourceGroups.moving(picked, toTop: false, in: sources()).map(\.bookSourceName), ["b", "d", "a", "c"])
    }

    func testStoreBatchActions() async throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("BookSourceKitTests-\(UUID().uuidString)").appendingPathComponent("sources.json")
        let store = BookSourceStore(fileURL: url)
        try await store.importSources(sources())
        let picked: Set<String> = ["https://b.com", "https://d.com"]
        try await store.setEnabled(picked, enabled: false)
        try await store.setExploreEnabled(picked, enabled: false)
        try await store.addGroup("测试", to: picked)
        var all = try await store.all()
        XCTAssertEqual(all.filter { !$0.enabled }.map(\.bookSourceName), ["b", "d"])
        XCTAssertEqual(all.filter { !$0.enabledExplore }.map(\.bookSourceName), ["b", "d"])
        XCTAssertEqual(all.filter { $0.bookSourceGroup == "测试" }.map(\.bookSourceName), ["b", "d"])
        try await store.removeGroup("测试", from: ["https://b.com"])
        try await store.move(["https://d.com"], toTop: true)
        all = try await store.all()
        XCTAssertEqual(all.map(\.bookSourceName), ["d", "a", "b", "c"])
        XCTAssertNil(all.first { $0.bookSourceName == "b" }?.bookSourceGroup)
        try await store.remove(["https://a.com", "https://c.com"])
        all = try await store.all()
        XCTAssertEqual(all.map(\.bookSourceName), ["d", "b"])
    }
}
