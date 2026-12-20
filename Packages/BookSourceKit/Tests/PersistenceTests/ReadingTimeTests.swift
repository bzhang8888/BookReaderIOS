import XCTest
@testable import Persistence

final class ReadingTimeTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    private var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        return calendar
    }

    func testTrackerCountsTimeBetweenActivity() {
        var tracker = ReadingTimeTracker()
        XCTAssertFalse(tracker.isRunning)
        XCTAssertEqual(tracker.take(at: at(100)), 0, "nothing counts before reading starts")
        tracker.activity(at: at(0))
        tracker.activity(at: at(40))
        tracker.activity(at: at(100))
        XCTAssertEqual(tracker.take(at: at(130)), 130)
        tracker.pause(at: at(160))
        XCTAssertFalse(tracker.isRunning)
        XCTAssertEqual(tracker.take(at: at(999)), 30, "time after pausing doesn't count")
    }

    func testIdleTimeOnlyCountsUpToTheLimitEvenWhenSavedOften() {
        var tracker = ReadingTimeTracker()
        tracker.activity(at: at(0))
        // Saved every minute while the phone sits untouched for 20 minutes.
        var saved: TimeInterval = 0
        for minute in 1...20 { saved += tracker.take(at: at(Double(minute) * 60)) }
        XCTAssertEqual(saved, ReadingTimeTracker.idleLimit)
        // Picking the phone back up starts counting again from there.
        tracker.activity(at: at(1500))
        XCTAssertEqual(tracker.take(at: at(1560)), 60)
    }

    func testAddingMergesIntoTheDaysEntryForTheBook() {
        var entries: [ReadingTimeEntry] = []
        entries = ReadingTimeStats.adding(60, bookName: "诡秘之主", author: "爱潜水的乌贼", day: "2026-12-20", to: entries)
        entries = ReadingTimeStats.adding(30, bookName: " 诡秘之主 ", author: "爱潜水的乌贼", day: "2026-12-20", to: entries)
        entries = ReadingTimeStats.adding(45, bookName: "诡秘之主", author: "爱潜水的乌贼", day: "2026-12-21", to: entries)
        entries = ReadingTimeStats.adding(0, bookName: "空", author: "", day: "2026-12-21", to: entries)
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].seconds, 90)
        XCTAssertEqual(ReadingTimeStats.total(entries), 135)
        XCTAssertEqual(ReadingTimeStats.byDay(entries), ["2026-12-20": 90, "2026-12-21": 45])
    }

    func testRestoringKeepsTheLargerCountInsteadOfAddingTwice() {
        let local = [ReadingTimeEntry(day: "2026-12-20", bookName: "甲", author: "", seconds: 100)]
        let backup = [
            ReadingTimeEntry(day: "2026-12-20", bookName: "甲", author: "", seconds: 80),
            ReadingTimeEntry(day: "2026-12-19", bookName: "甲", author: "", seconds: 50),
        ]
        let once = ReadingTimeStats.merging(backup, into: local)
        XCTAssertEqual(ReadingTimeStats.total(once), 150)
        XCTAssertEqual(ReadingTimeStats.merging(backup, into: once), once)
    }

    func testBookTotalsAndOneDaysBooks() {
        let entries = [
            ReadingTimeEntry(day: "2026-12-18", bookName: "甲", author: "A", seconds: 600),
            ReadingTimeEntry(day: "2026-12-20", bookName: "甲", author: "A", seconds: 300),
            ReadingTimeEntry(day: "2026-12-20", bookName: "乙", author: "B", seconds: 1200),
            ReadingTimeEntry(day: "2026-12-20", bookName: "丙", author: "", seconds: 30),
        ]
        let totals = ReadingTimeStats.byBook(entries)
        XCTAssertEqual(totals.map(\.bookName), ["乙", "甲", "丙"])
        XCTAssertEqual(totals[1].seconds, 900)
        XCTAssertEqual(totals[1].days, 2)
        XCTAssertEqual(totals[1].lastDay, "2026-12-20")
        XCTAssertEqual(ReadingTimeStats.books(on: "2026-12-20", entries).map(\.bookName), ["乙", "甲", "丙"])
        XCTAssertEqual(ReadingTimeStats.readingDays(entries), 2, "the 30-second day counts, the 18th and 20th do")
    }

    func testStreakRunsUpToTodayOrYesterday() {
        let calendar = utc
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 9))!
        func entry(_ day: String, _ seconds: Double = 600) -> ReadingTimeEntry {
            ReadingTimeEntry(day: day, bookName: "甲", author: "", seconds: seconds)
        }
        let throughYesterday = [entry("2026-12-17"), entry("2026-12-18"), entry("2026-12-19"), entry("2026-12-15")]
        XCTAssertEqual(ReadingTimeStats.streak(throughYesterday, today: today, calendar: calendar), 3)
        XCTAssertEqual(ReadingTimeStats.streak(throughYesterday + [entry("2026-12-20")], today: today, calendar: calendar), 4)
        XCTAssertEqual(ReadingTimeStats.streak([entry("2026-12-18")], today: today, calendar: calendar), 0)
        XCTAssertEqual(ReadingTimeStats.streak([entry("2026-12-20", 20)], today: today, calendar: calendar), 0, "under a minute")
    }

    func testMonthGridStartsOnTheCalendarsFirstWeekday() {
        // 2026-12-01 is a Tuesday: one blank before it when weeks start on Monday.
        let grid = ReadingTimeStats.monthGrid(year: 2026, month: 12, calendar: utc)
        XCTAssertEqual(grid.count, 1 + 31)
        XCTAssertNil(grid[0])
        XCTAssertEqual(grid[1], "2026-12-01")
        XCTAssertEqual(grid.last, "2026-12-31")
        var sundayFirst = utc
        sundayFirst.firstWeekday = 1
        XCTAssertEqual(ReadingTimeStats.monthGrid(year: 2026, month: 12, calendar: sundayFirst).prefix(3), [nil, nil, "2026-12-01"])
        XCTAssertEqual(ReadingTimeStats.dayKey(Date(timeIntervalSince1970: 0), calendar: utc), "1970-01-01")
    }

    func testFormat() {
        XCTAssertEqual(ReadingTimeStats.format(30), "不到 1 分钟")
        XCTAssertEqual(ReadingTimeStats.format(25 * 60 + 20), "25 分钟")
        XCTAssertEqual(ReadingTimeStats.format(2 * 3600), "2 小时")
        XCTAssertEqual(ReadingTimeStats.format(3 * 3600 + 5 * 60), "3 小时 5 分钟")
    }

    func testCompactHeatLevelRecentDaysAndAxis() {
        XCTAssertEqual(ReadingTimeStats.compact(0), "0 分钟")
        XCTAssertEqual(ReadingTimeStats.compact(59 * 60), "59 分钟")
        XCTAssertEqual(ReadingTimeStats.compact(90 * 60), "1.5 小时")
        XCTAssertEqual(ReadingTimeStats.compact(2 * 3600 + 50), "2 小时")
        XCTAssertEqual(ReadingTimeStats.compact(150 * 3600), "150 小时")

        let samples: [Double] = [30, 60, 840, 900, 2700, 3600, 18000]
        XCTAssertEqual(samples.map { ReadingTimeStats.heatLevel($0) }, [0, 1, 1, 2, 3, 4, 4])

        let calendar = utc
        let today = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2, hour: 22))!
        let entries = [
            ReadingTimeEntry(day: "2026-12-02", bookName: "甲", author: "", seconds: 300),
            ReadingTimeEntry(day: "2026-11-30", bookName: "甲", author: "", seconds: 120),
            ReadingTimeEntry(day: "2026-11-30", bookName: "乙", author: "", seconds: 60),
        ]
        let days = ReadingTimeStats.recentDays(3, today: today, entries, calendar: calendar)
        XCTAssertEqual(days.map(\.day), ["2026-11-30", "2026-12-01", "2026-12-02"])
        XCTAssertEqual(days.map(\.seconds), [180, 0, 300])

        XCTAssertEqual(ReadingTimeStats.axisMaximum(minutes: 0), 10)
        XCTAssertEqual(ReadingTimeStats.axisMaximum(minutes: 16), 20)
        XCTAssertEqual(ReadingTimeStats.axisMaximum(minutes: 61), 90)
        XCTAssertEqual(ReadingTimeStats.axisMaximum(minutes: 2000), 2040)
    }

    func testStoreAddsMergesAndClears() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("reading-time-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = ReadingTimeStore(fileURL: url)
        let calendar = utc
        let noon = calendar.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!
        try await store.add(seconds: 120, bookName: "甲", author: "A", at: noon, calendar: calendar)
        try await store.add(seconds: 60, bookName: "甲", author: "A", at: noon, calendar: calendar)
        try await store.add(seconds: 60, bookName: "  ", author: "A", at: noon, calendar: calendar)
        var all = try await store.all()
        XCTAssertEqual(all, [ReadingTimeEntry(day: "2026-12-20", bookName: "甲", author: "A", seconds: 180)])

        try await store.merge([ReadingTimeEntry(day: "2026-12-19", bookName: "乙", author: "", seconds: 30)])
        all = try await store.all()
        XCTAssertEqual(all.count, 2)

        try await store.removeAll()
        all = try await store.all()
        XCTAssertTrue(all.isEmpty)
    }
}
