import XCTest
import BookSourceModel
@testable import Persistence

final class SourceImportPlanTests: XCTestCase {
    private func source(_ url: String, name: String = "源", group: String? = nil, enabled: Bool = true, updated: Int64? = nil) -> BookSource {
        BookSource(bookSourceUrl: url, bookSourceName: name, bookSourceGroup: group, enabled: enabled, lastUpdateTime: updated)
    }

    func testClassifiesNewUpdateAndExisting() {
        let plan = SourceImportPlan(
            incoming: [source("a", updated: 5), source("b", updated: 10), source("c", updated: 3), source("d")],
            installed: [source("b", updated: 7), source("c", updated: 3)]
        )
        XCTAssertEqual(plan.items.map(\.status), [.new, .update, .existing, .new])
        XCTAssertEqual(plan.defaultSelection, ["a", "b", "d"])
        XCTAssertEqual(plan.count(.new), 2)
        XCTAssertEqual(plan.count(.update), 1)
        XCTAssertEqual(plan.count(.existing), 1)
    }

    func testDuplicateUrlsInTheFileKeepTheLastCopy() {
        let plan = SourceImportPlan(incoming: [source("a", name: "旧"), source("b"), source("a", name: "新")], installed: [])
        XCTAssertEqual(plan.items.map(\.incoming.bookSourceName), ["源", "新"])
        XCTAssertEqual(plan.items.map(\.id), ["b", "a"])
    }

    func testOnlySelectedAreImported() {
        let plan = SourceImportPlan(incoming: [source("a"), source("b"), source("c")], installed: [])
        XCTAssertEqual(plan.sourcesToImport(selected: ["c", "a"], options: .init()).map(\.bookSourceUrl), ["a", "c"])
    }

    func testKeepOptionsApplyOnlyToSourcesThatReplaceAnInstalledOne() {
        let plan = SourceImportPlan(
            incoming: [source("a", name: "新名", group: "新组", enabled: true, updated: 9), source("b", name: "全新", group: "G")],
            installed: [source("a", name: "我的名字", group: "我的组", enabled: false, updated: 1)]
        )
        let result = plan.sourcesToImport(selected: ["a", "b"], options: .init(keepName: true, keepGroup: true, keepEnabled: true))
        XCTAssertEqual(result[0].bookSourceName, "我的名字")
        XCTAssertEqual(result[0].bookSourceGroup, "我的组")
        XCTAssertFalse(result[0].enabled)
        XCTAssertEqual(result[1].bookSourceName, "全新")
        XCTAssertEqual(result[1].bookSourceGroup, "G")
        XCTAssertTrue(result[1].enabled)
    }

    func testExtraGroupIsAppendedOnceAndSplitsOnLegadoSeparators() {
        let plan = SourceImportPlan(
            incoming: [source("a", group: "小说，精品"), source("b"), source("c", group: "导入")], installed: []
        )
        let result = plan.sourcesToImport(selected: ["a", "b", "c"], options: .init(extraGroup: " 导入 "))
        XCTAssertEqual(result.map(\.bookSourceGroup), ["小说,精品,导入", "导入", "导入"])
    }
}
