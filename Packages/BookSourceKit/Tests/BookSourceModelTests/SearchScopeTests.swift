import XCTest
@testable import BookSourceModel

final class SearchScopeTests: XCTestCase {
    private let sources = [
        BookSource(bookSourceUrl: "https://a.com", bookSourceName: "甲", bookSourceGroup: "精品"),
        BookSource(bookSourceUrl: "https://b.com", bookSourceName: "乙", bookSourceGroup: "精品,快速"),
        BookSource(bookSourceUrl: "https://c.com", bookSourceName: "丙", bookSourceGroup: "其他；快速"),
        BookSource(bookSourceUrl: "https://d.com", bookSourceName: "丁"),
    ]

    func testAllReturnsEverySource() {
        XCTAssertEqual(SearchScope.all.resolve(sources).count, 4)
        XCTAssertTrue(SearchScope.all.isAll)
    }

    func testGroupsMatchAnyListedGroupIncludingMultiGroupSources() {
        let urls = SearchScope.groups(["快速"]).resolve(sources).map(\.bookSourceUrl)
        XCTAssertEqual(urls, ["https://b.com", "https://c.com"])
        let both = SearchScope.groups(["精品", "其他"]).resolve(sources).map(\.bookSourceUrl)
        XCTAssertEqual(both, ["https://a.com", "https://b.com", "https://c.com"])
    }

    func testPickedSourcesKeepOriginalOrder() {
        let urls = SearchScope.sources(["https://d.com", "https://a.com"]).resolve(sources).map(\.bookSourceUrl)
        XCTAssertEqual(urls, ["https://a.com", "https://d.com"])
    }

    func testScopeThatMatchesNothingFallsBackToAll() {
        let scope = SearchScope.groups(["不存在"])
        XCTAssertTrue(scope.isEmpty(in: sources))
        XCTAssertEqual(scope.resolve(sources).count, 4)
        XCTAssertEqual(SearchScope.sources(["https://gone.com"]).resolve(sources).count, 4)
    }

    func testDisplayNames() {
        XCTAssertEqual(SearchScope.all.displayName(in: sources), "全部书源")
        XCTAssertEqual(SearchScope.groups(["精品", "快速"]).displayName(in: sources), "精品、快速")
        XCTAssertEqual(SearchScope.sources(["https://b.com"]).displayName(in: sources), "乙")
        XCTAssertEqual(SearchScope.sources(["https://b.com", "https://c.com", "https://d.com"]).displayName(in: sources), "乙 +2")
    }

    func testGroupNamesAreCollectedAndSorted() {
        XCTAssertEqual(SearchScope.allGroupNames(in: sources), ["其他", "快速", "精品"].sorted())
    }

    func testStorageRoundTripAndBadInputFallsBackToAll() {
        for scope in [SearchScope.all, .groups(["精品"]), .sources(["https://a.com", "https://b.com"])] {
            XCTAssertEqual(SearchScope(storageString: scope.storageString), scope)
        }
        XCTAssertEqual(SearchScope(storageString: ""), .all)
        XCTAssertEqual(SearchScope(storageString: "garbage"), .all)
    }

    func testPrecisionFilter() {
        XCTAssertTrue(PrecisionSearchFilter.keeps(name: "大明王朝", author: nil, kind: nil, keyword: "大明"))
        XCTAssertTrue(PrecisionSearchFilter.keeps(name: "某书", author: "大明作者", kind: nil, keyword: "大明"))
        XCTAssertTrue(PrecisionSearchFilter.keeps(name: "某书", author: nil, kind: "大明历史", keyword: "大明"))
        XCTAssertFalse(PrecisionSearchFilter.keeps(name: "明朝那些事", author: "当年明月", kind: "历史", keyword: "大明"))
        XCTAssertTrue(PrecisionSearchFilter.keeps(name: "任何", author: nil, kind: nil, keyword: "  "))
    }
}
