import XCTest
@testable import Persistence

final class BackupHistoryTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC")!

    private func date(_ day: Int, _ hour: Int = 9, minute: Int = 0) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    func testNamesCarryTheDateAndDeviceAndReadBack() {
        let name = BackupHistory.fileName(date: date(20, 21, minute: 30), device: "Bryan 的 iPhone", timeZone: utc)
        XCTAssertEqual(name, "backup-2026-12-20-213000-Bryan 的 iPhone.json")
        let parsed = BackupHistory.parse(name, timeZone: utc)
        XCTAssertEqual(parsed?.date, date(20, 21, minute: 30))
        XCTAssertEqual(parsed?.device, "Bryan 的 iPhone")

        XCTAssertEqual(BackupHistory.fileName(date: date(1), device: "  ", timeZone: utc), "backup-2026-12-01-090000.json")
        XCTAssertEqual(BackupHistory.parse("backup-2026-12-01-090000.json", timeZone: utc)?.device, "")
        XCTAssertEqual(BackupHistory.fileName(date: date(1), device: "a/b:c", timeZone: utc), "backup-2026-12-01-090000-a_b_c.json")

        for other in ["book_sources.json", "backup-2026-12-01.json", "backup-2026-13-01-090000.json", "backup-2026-12-01-090000x.json", "notes.txt"] {
            XCTAssertNil(BackupHistory.parse(other, timeZone: utc), other)
        }
    }

    func testFilesAreNewestFirst() {
        let names = [
            "backup-2026-12-18-090000-A.json", "shelf.json", "backup-2026-12-20-090000-B.json", "backup-2026-12-19-090000-A.json",
        ]
        XCTAssertEqual(BackupHistory.files(named: names, timeZone: utc).map(\.device), ["B", "A", "A"])
    }

    func testDueAfterTheIntervalWithAnHoursSlack() {
        XCTAssertTrue(BackupHistory.isDue(last: nil, now: date(20), intervalDays: 1))
        XCTAssertFalse(BackupHistory.isDue(last: date(20, 9, minute: 5), now: date(20, 22), intervalDays: 1))
        XCTAssertTrue(BackupHistory.isDue(last: date(19, 9, minute: 5), now: date(20, 9), intervalDays: 1))
        XCTAssertFalse(BackupHistory.isDue(last: date(18), now: date(20), intervalDays: 7))
        XCTAssertTrue(BackupHistory.isDue(last: date(13), now: date(20), intervalDays: 7))
        XCTAssertTrue(BackupHistory.isDue(last: date(25), now: date(20), intervalDays: 1), "a last backup in the future (clock changed) doesn't block")
    }

    func testPruningKeepsTheNewestOfThisDeviceOnly() {
        let files = BackupHistory.files(named: [
            "backup-2026-12-16-090000-A.json", "backup-2026-12-17-090000-A.json", "backup-2026-12-18-090000-A.json",
            "backup-2026-12-19-090000-A.json", "backup-2026-12-10-090000-B.json",
        ], timeZone: utc)
        let doomed = BackupHistory.filesToDelete(files, keep: 2, device: "A")
        XCTAssertEqual(doomed.map(\.name), ["backup-2026-12-17-090000-A.json", "backup-2026-12-16-090000-A.json"])
        XCTAssertTrue(BackupHistory.filesToDelete(files, keep: 5, device: "A").isEmpty)
        XCTAssertEqual(BackupHistory.filesToDelete(files, keep: 0, device: "A").count, 3, "always keeps at least one")
    }
}
