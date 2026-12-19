import XCTest
@testable import Persistence

final class ShelfGroupTabsTests: XCTestCase {
    private func book(_ url: String, groups: [String]) -> ShelfBook {
        ShelfBook(bookSourceUrl: "s", bookUrl: url, name: url, tocUrl: url, groups: groups)
    }

    func testTabsListAllThenSortedGroupsThenUngrouped() {
        let books = [book("a", groups: ["玄幻"]), book("b", groups: []), book("c", groups: ["在读", " 玄幻 "])]
        let tabs = ShelfGroupTabs.tabs(books: books, registeredGroups: ["收藏", ""])
        XCTAssertEqual(tabs.map(\.displayName), ["全部", "收藏", "玄幻", "在读", "未分组"].sortedAsTabs())
        XCTAssertEqual(tabs.first, .all)
        XCTAssertEqual(tabs.last, .ungrouped)
    }

    func testNoUngroupedTabWhenEveryBookHasAGroup() {
        let tabs = ShelfGroupTabs.tabs(books: [book("a", groups: ["甲"])], registeredGroups: [])
        XCTAssertEqual(tabs, [.all, .group("甲")])
    }

    func testFilterKeepsOrderAndHandlesMultiGroupBooks() {
        let books = [book("a", groups: ["甲"]), book("b", groups: []), book("c", groups: ["乙", "甲"]), book("d", groups: ["  "])]
        XCTAssertEqual(ShelfGroupTabs.filter(books, by: .all).map(\.bookUrl), ["a", "b", "c", "d"])
        XCTAssertEqual(ShelfGroupTabs.filter(books, by: .group("甲")).map(\.bookUrl), ["a", "c"])
        XCTAssertEqual(ShelfGroupTabs.filter(books, by: .ungrouped).map(\.bookUrl), ["b", "d"])
    }

    func testRawValueRoundTrips() {
        for tab in [ShelfGroupTab.all, .ungrouped, .group("玄幻"), .group("group:odd")] {
            XCTAssertEqual(ShelfGroupTab(rawValue: tab.rawValue), tab)
        }
        XCTAssertEqual(ShelfGroupTab(rawValue: "garbage"), .all)
    }
}

private extension Array where Element == String {
    /// Expected order: 全部 first, 未分组 last, groups in between by `localizedStandardCompare`.
    func sortedAsTabs() -> [String] {
        let middle = filter { $0 != "全部" && $0 != "未分组" }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return ["全部"] + middle + ["未分组"]
    }
}
