import XCTest
@testable import Persistence

final class ShelfLayoutTests: XCTestCase {
    func testStoredValuesAndFallback() {
        XCTAssertEqual(ShelfLayout(stored: "grid4"), .grid4)
        XCTAssertEqual(ShelfLayout(stored: ""), .list)
        XCTAssertEqual(ShelfLayout(stored: "grid9"), .list)
    }

    func testColumnsAndNames() {
        XCTAssertEqual(ShelfLayout.list.columns, 1)
        XCTAssertFalse(ShelfLayout.list.isGrid)
        XCTAssertEqual(ShelfLayout.grid5.columns, 5)
        XCTAssertEqual(ShelfLayout.grid3.displayName, "网格 3 列")
        XCTAssertEqual(ShelfLayout.list.displayName, "列表")
    }

    func testGridForColumnsClamps() {
        XCTAssertEqual(ShelfLayout.grid(columns: 2), .grid3)
        XCTAssertEqual(ShelfLayout.grid(columns: 4), .grid4)
        XCTAssertEqual(ShelfLayout.grid(columns: 8), .grid6)
    }
}
