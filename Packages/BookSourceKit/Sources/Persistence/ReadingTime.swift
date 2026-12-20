import Foundation

/// 阅读时长: how long was spent reading one book on one day. Books are told apart by title and
/// author (like Legado's 阅读记录, which keys by book name), so the time keeps adding up after
/// 换源 or re-importing a local file.
public struct ReadingTimeEntry: Codable, Equatable, Sendable, Identifiable {
    /// The local calendar day, `yyyy-MM-dd`.
    public var day: String
    public var bookName: String
    public var author: String
    public var seconds: Double

    public init(day: String, bookName: String, author: String, seconds: Double) {
        self.day = day
        self.bookName = bookName
        self.author = author
        self.seconds = seconds
    }

    public var bookKey: String { Self.bookKey(name: bookName, author: author) }
    public var id: String { day + "\u{1}" + bookKey }

    public static func bookKey(name: String, author: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines) + "\u{1}" + author.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Counts active reading time from activity reports (page turns, taps, read-aloud moving on,
/// coming back to the app). Time after the last report only counts up to `idleLimit`: a phone left
/// open on one page isn't hours of reading. Saving what's been counted (`take`) doesn't restart
/// that limit -- only real activity does.
public struct ReadingTimeTracker: Equatable, Sendable {
    public static let idleLimit: TimeInterval = 5 * 60

    public private(set) var pending: TimeInterval = 0
    private var lastActivity: Date?
    private var countedUntil: Date?

    public init() {}

    public var isRunning: Bool { lastActivity != nil }

    /// The reader was used at `date` (also starts counting when stopped).
    public mutating func activity(at date: Date) {
        count(until: date)
        lastActivity = date
        countedUntil = date
    }

    /// Stops counting (app in the background, reader closed).
    public mutating func pause(at date: Date) {
        count(until: date)
        lastActivity = nil
        countedUntil = nil
    }

    /// Hands over the time counted so far (to be saved); counting carries on.
    public mutating func take(at date: Date) -> TimeInterval {
        count(until: date)
        defer { pending = 0 }
        return pending
    }

    private mutating func count(until date: Date) {
        guard let lastActivity, let countedUntil else { return }
        let end = min(date, lastActivity.addingTimeInterval(Self.idleLimit))
        guard end > countedUntil else { return }
        pending += end.timeIntervalSince(countedUntil)
        self.countedUntil = end
    }
}

/// Totals for one book across every day it was read.
public struct ReadingTimeBookTotal: Equatable, Sendable, Identifiable {
    public let bookName: String
    public let author: String
    public let seconds: Double
    public let days: Int
    public let lastDay: String
    public var id: String { ReadingTimeEntry.bookKey(name: bookName, author: author) }
}

/// One day's total, for the 近 7 天 bars.
public struct ReadingTimeDay: Equatable, Sendable, Identifiable {
    public let day: String
    public let date: Date
    public let seconds: Double
    public var id: String { day }
}

/// The 阅读统计 numbers worked out from the saved entries.
public enum ReadingTimeStats {
    public static func dayKey(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// `seconds` more for a book on a day, merged into that day's entry for the book.
    public static func adding(
        _ seconds: Double, bookName: String, author: String, day: String, to entries: [ReadingTimeEntry]
    ) -> [ReadingTimeEntry] {
        guard seconds > 0 else { return entries }
        var result = entries
        let key = ReadingTimeEntry.bookKey(name: bookName, author: author)
        if let index = result.firstIndex(where: { $0.day == day && $0.bookKey == key }) {
            result[index].seconds += seconds
        } else {
            result.append(ReadingTimeEntry(day: day, bookName: bookName, author: author, seconds: seconds))
        }
        return result
    }

    /// Restoring a backup: for each day and book the larger count wins, so restoring twice -- or
    /// onto a phone that already has part of the same history -- never counts anything twice.
    public static func merging(_ incoming: [ReadingTimeEntry], into entries: [ReadingTimeEntry]) -> [ReadingTimeEntry] {
        var result = entries
        var indexById = Dictionary(result.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        for entry in incoming {
            if let index = indexById[entry.id] {
                result[index].seconds = max(result[index].seconds, entry.seconds)
            } else {
                indexById[entry.id] = result.count
                result.append(entry)
            }
        }
        return result
    }

    public static func total(_ entries: [ReadingTimeEntry]) -> Double {
        entries.reduce(0) { $0 + $1.seconds }
    }

    public static func byDay(_ entries: [ReadingTimeEntry]) -> [String: Double] {
        entries.reduce(into: [:]) { $0[$1.day, default: 0] += $1.seconds }
    }

    /// Most-read first.
    public static func byBook(_ entries: [ReadingTimeEntry]) -> [ReadingTimeBookTotal] {
        Dictionary(grouping: entries, by: \.bookKey).values.compactMap { group -> ReadingTimeBookTotal? in
            guard let latest = group.max(by: { $0.day < $1.day }) else { return nil }
            return ReadingTimeBookTotal(
                bookName: latest.bookName, author: latest.author, seconds: total(group),
                days: Set(group.map(\.day)).count, lastDay: latest.day
            )
        }
        .sorted { ($0.seconds, $1.bookName) > ($1.seconds, $0.bookName) }
    }

    /// One day's books, most-read first.
    public static func books(on day: String, _ entries: [ReadingTimeEntry]) -> [ReadingTimeEntry] {
        entries.filter { $0.day == day }.sorted { $0.seconds > $1.seconds }
    }

    /// Days with at least `minimum` seconds of reading.
    public static func readingDays(_ entries: [ReadingTimeEntry], minimum: Double = 60) -> Int {
        byDay(entries).values.filter { $0 >= minimum }.count
    }

    /// Consecutive days with at least `minimum` seconds read, up to today -- or up to yesterday
    /// while today hasn't been read yet (the streak isn't broken until the day is over).
    public static func streak(
        _ entries: [ReadingTimeEntry], today: Date, calendar: Calendar = .current, minimum: Double = 60
    ) -> Int {
        let days = byDay(entries)
        func read(_ date: Date) -> Bool { (days[dayKey(date, calendar: calendar)] ?? 0) >= minimum }
        var day = calendar.startOfDay(for: today)
        if !read(day) {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = yesterday
        }
        var count = 0
        while read(day) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return count
    }

    /// A month laid out for a calendar grid: `nil` for the blank cells before the 1st (so the first
    /// column is the calendar's first weekday), then that month's day keys.
    public static func monthGrid(year: Int, month: Int, calendar: Calendar = .current) -> [String?] {
        guard let first = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
              let range = calendar.range(of: .day, in: .month, for: first) else { return [] }
        let weekday = calendar.component(.weekday, from: first)
        let blanks = (weekday - calendar.firstWeekday + 7) % 7
        let days = range.map { String(format: "%04d-%02d-%02d", year, month, $0) }
        return Array(repeating: nil, count: blanks) + days
    }

    /// 「不到 1 分钟」/「25 分钟」/「3 小时 5 分钟」/「2 小时」.
    public static func format(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        guard minutes > 0 else { return "不到 1 分钟" }
        guard minutes >= 60 else { return "\(minutes) 分钟" }
        let rest = minutes % 60
        return rest == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(rest) 分钟"
    }

    /// Short form for a stat tile: 「0 分钟」/「25 分钟」/「1.5 小时」/「120 小时」.
    public static func compact(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        guard minutes >= 60 else { return "\(max(minutes, 0)) 分钟" }
        let hours = seconds / 3600
        guard hours < 100 else { return "\(Int(hours)) 小时" }
        let text = String(format: "%.1f", (hours * 10).rounded(.down) / 10)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " 小时"
    }

    /// The reading calendar's colour step for a day: 0 = under a minute, then under 15 minutes,
    /// under 30, under an hour, an hour or more.
    public static func heatLevel(_ seconds: Double) -> Int {
        switch seconds {
        case ..<60: return 0
        case ..<(15 * 60): return 1
        case ..<(30 * 60): return 2
        case ..<(60 * 60): return 3
        default: return 4
        }
    }

    /// The last `count` days up to and including `today`, oldest first, with each day's total.
    public static func recentDays(
        _ count: Int, today: Date, _ entries: [ReadingTimeEntry], calendar: Calendar = .current
    ) -> [ReadingTimeDay] {
        let totals = byDay(entries)
        let start = calendar.startOfDay(for: today)
        return (0..<max(count, 0)).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: start) else { return nil }
            let key = dayKey(date, calendar: calendar)
            return ReadingTimeDay(day: key, date: date, seconds: totals[key] ?? 0)
        }
    }

    /// A clean top for a minutes axis -- the smallest of 10 / 20 / 30 / 60 / 90 / 120 / ... at or
    /// above the largest value; its half (the middle gridline) is a whole number too.
    public static func axisMaximum(minutes: Double) -> Double {
        let steps: [Double] = [10, 20, 30, 60, 90, 120, 180, 240, 360, 480, 600, 720, 960, 1200, 1440]
        return steps.first { $0 >= minutes } ?? (minutes / 60).rounded(.up) * 60
    }
}

/// Saved 阅读时长 entries (`reading_time.json`).
public actor ReadingTimeStore {
    private let store: JSONFileStore<[ReadingTimeEntry]>

    public init(fileURL: URL) {
        self.store = JSONFileStore(fileURL: fileURL)
    }

    public func all() async throws -> [ReadingTimeEntry] {
        try await store.load() ?? []
    }

    public func add(
        seconds: Double, bookName: String, author: String, at date: Date, calendar: Calendar = .current
    ) async throws {
        guard seconds > 0, !bookName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let day = ReadingTimeStats.dayKey(date, calendar: calendar)
        try await store.save(ReadingTimeStats.adding(seconds, bookName: bookName, author: author, day: day, to: all()))
    }

    /// Restore from a backup (see `ReadingTimeStats.merging`).
    public func merge(_ entries: [ReadingTimeEntry]) async throws {
        try await store.save(ReadingTimeStats.merging(entries, into: all()))
    }

    public func removeAll() async throws {
        try await store.save([])
    }
}
