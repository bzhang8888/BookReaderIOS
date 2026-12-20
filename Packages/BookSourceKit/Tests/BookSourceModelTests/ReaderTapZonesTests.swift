import XCTest
@testable import BookSourceModel

final class ReaderTapZonesTests: XCTestCase {
    func testZoneIsTheThirdTheTouchFallsIn() {
        let size = (width: 390.0, height: 844.0)
        XCTAssertEqual(zone(10, 10, size), [0, 0])
        XCTAssertEqual(zone(195, 422, size), [1, 1])
        XCTAssertEqual(zone(389, 843, size), [2, 2])
        XCTAssertEqual(zone(200, 700, size), [2, 1])
        // Out-of-range points clamp to the edge zones; a zero-sized area falls back to the middle.
        XCTAssertEqual(zone(-5, 900, size), [2, 0])
        XCTAssertEqual(ReaderTapZoneGrid.zone(x: 1, y: 1, width: 0, height: 0).row, 1)
    }

    private func zone(_ x: Double, _ y: Double, _ size: (width: Double, height: Double)) -> [Int] {
        let z = ReaderTapZoneGrid.zone(x: x, y: y, width: size.width, height: size.height)
        return [z.row, z.col]
    }

    func testPagedDefaultTurnsPagesOnTheSidesAndShowsTheMenuInTheMiddle() {
        let grid = ReaderTapZoneGrid.pagedStandard
        for row in 0..<3 {
            XCTAssertEqual(grid.action(row: row, col: 0), .previousPage)
            XCTAssertEqual(grid.action(row: row, col: 1), .toggleChrome)
            XCTAssertEqual(grid.action(row: row, col: 2), .nextPage)
        }
        // Scroll mode's default is unchanged.
        XCTAssertEqual(ReaderTapZoneGrid.standard.action(row: 1, col: 2), .nextChapter)
    }

    func testDecodeFallsBackToTheGivenDefault() {
        XCTAssertEqual(ReaderTapZoneGrid.decode("", fallback: .pagedStandard), .pagedStandard)
        XCTAssertEqual(ReaderTapZoneGrid.decode("garbage"), .standard)
        XCTAssertEqual(ReaderTapZoneGrid.decode(#"{"actions":["none"]}"#, fallback: .pagedStandard), .pagedStandard)
        var custom = ReaderTapZoneGrid.pagedStandard
        custom.setAction(.openToc, row: 0, col: 0)
        XCTAssertEqual(ReaderTapZoneGrid.decode(custom.encoded(), fallback: .pagedStandard), custom)
        XCTAssertEqual(ReaderTapZoneGrid.decode(ReaderTapZoneGrid.pagedStandardEncoded, fallback: .standard), .pagedStandard)
    }

    func testOutOfRangeCellsAreSafe() {
        var grid = ReaderTapZoneGrid.standard
        grid.setAction(.openToc, row: 5, col: 5)
        XCTAssertEqual(grid, .standard)
        XCTAssertEqual(grid.action(row: 9, col: 9), .toggleChrome)
    }
}
